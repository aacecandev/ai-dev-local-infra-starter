"""REQ-025 / T-067 — inference API for the Titanic champion.

Spec: specs/requirements.md#REQ-025. Serves the version of `titanic-survival` that holds the
alias `champion` in MLflow (set by the training flow, REQ-021). The model is loaded at start and
the alias is checked every RELOAD_SECONDS: when it moves, the new version is loaded and swapped
in, so a new champion needs no restart. A failed check keeps serving the loaded version.

Every prediction is stored in datasets-db (`serving.predictions`, REQ-027) by a background
thread, when PGHOST is set (libpq variables, role `serving`, insert only); a database problem drops
rows (counted in /metrics) and never fails /predict.

Metrics at /metrics (REQ-026): requests and latency by route, the loaded champion, reloads by
outcome, predicted probabilities. Reloads are logged at INFO on stderr.

Settings (environment): MLFLOW_TRACKING_URI, MLFLOW_TRACKING_USERNAME/PASSWORD (user `serving`,
READ on the model), MODEL_NAME (titanic-survival), MODEL_ALIAS (champion), RELOAD_SECONDS (60).
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
import os
import queue
import threading
import time
from typing import Annotated, Literal

import mlflow
import mlflow.sklearn
import pandas as pd
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import RedirectResponse, Response
from prometheus_client import (
    CONTENT_TYPE_LATEST,
    CollectorRegistry,
    Counter,
    Gauge,
    Histogram,
    generate_latest,
)
from pydantic import BaseModel, BeforeValidator, Field

log = logging.getLogger("serving")

# Columns the training pipeline was fitted on (titanic_model.FEATURES), in order.
FEATURES = ["age", "sib_sp", "parch", "fare", "pclass", "sex", "embarked"]


def _text(case: str):
    """Strip and normalize case, as titanic_eda.clean() does with the training data."""

    def normalize(value):
        if isinstance(value, str):
            value = value.strip()
            return getattr(value, case)() if value else None
        return value

    return BeforeValidator(normalize)


class Passenger(BaseModel):
    pclass: Literal[1, 2, 3]
    sex: Annotated[Literal["male", "female"], _text("lower")]
    age: float | None = Field(ge=0, le=120)
    sib_sp: int = Field(ge=0)
    parch: int = Field(ge=0)
    fare: float | None = Field(ge=0)
    embarked: Annotated[Literal["C", "Q", "S"] | None, _text("upper")]


class PredictRequest(BaseModel):
    passengers: list[Passenger] = Field(min_length=1, max_length=1000)


class Metrics:
    """Prometheus metrics of one app (its own registry, so several apps in tests stay apart)."""

    def __init__(self):
        self.registry = CollectorRegistry()
        r = self.registry
        self.requests = Counter(
            "serving_requests", "HTTP requests.", ["route", "status"], registry=r
        )
        self.latency = Histogram(
            "serving_request_duration_seconds",
            "Request latency.",
            ["route"],
            registry=r,
        )
        self.loaded = Gauge(
            "serving_model_loaded", "1 when a champion is loaded.", registry=r
        )
        self.info = Gauge(
            "serving_model_info",
            "The loaded champion (value 1).",
            ["name", "version"],
            registry=r,
        )
        self.reloads = Counter(
            "serving_model_reloads",
            "Alias checks that loaded a version or failed.",
            ["outcome"],
            registry=r,
        )
        self.probability = Histogram(
            "serving_prediction_probability",
            "Predicted survival probabilities.",
            buckets=[i / 10 for i in range(1, 11)],
            registry=r,
        )
        self.predictions = Counter(
            "serving_predictions", "Predictions by outcome.", ["survived"], registry=r
        )
        self.stored = Counter(
            "serving_prediction_log_rows",
            "Predictions written to datasets-db, or dropped.",
            ["outcome"],
            registry=r,
        )


def _log_to_stderr() -> None:
    """uvicorn configures only its own loggers: give `serving` an INFO handler once."""
    if not log.handlers:
        handler = logging.StreamHandler()
        handler.setFormatter(
            logging.Formatter("%(levelname)s:     %(name)s: %(message)s")
        )
        log.addHandler(handler)
    log.setLevel(logging.INFO)


INSERT = (
    "INSERT INTO serving.predictions (model_version, pclass, sex, age, sib_sp, parch, fare,"
    " embarked, probability, survived) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)"
)


class PredictionLog:
    """Writes predictions to datasets-db from a background thread; never blocks /predict.

    Enabled when PGHOST is set (libpq reads PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD,
    PGSSLMODE). Rows that cannot be written (database down, queue full) are dropped and counted.
    """

    def __init__(self, metrics: Metrics, capacity: int = 10_000):
        self.enabled = bool(os.environ.get("PGHOST"))
        self.metrics = metrics
        self._queue: queue.Queue = queue.Queue(maxsize=capacity)
        self._conn = None
        if self.enabled:
            threading.Thread(
                target=self._run, name="prediction-log", daemon=True
            ).start()

    def add(self, rows: list[tuple]) -> None:
        if not self.enabled:
            return
        try:
            self._queue.put_nowait(rows)
        except queue.Full:
            self.metrics.stored.labels("dropped").inc(len(rows))

    def flush(self, timeout: float = 30) -> None:
        """Wait until every queued row was written or dropped (tests, shutdown)."""
        deadline = time.monotonic() + timeout
        while self._queue.unfinished_tasks and time.monotonic() < deadline:
            time.sleep(0.05)

    def _run(self) -> None:
        import psycopg

        while True:
            rows = self._queue.get()
            try:
                if self._conn is None or self._conn.closed:
                    self._conn = psycopg.connect(autocommit=True)
                with self._conn.cursor() as cur:
                    cur.executemany(INSERT, rows)
                self.metrics.stored.labels("stored").inc(len(rows))
            except Exception as err:  # noqa: BLE001 - monitoring data, never fatal
                log.warning("cannot store %d predictions: %s", len(rows), err)
                self.metrics.stored.labels("dropped").inc(len(rows))
                self._conn = None
            finally:
                self._queue.task_done()


class Champion:
    """The loaded champion; refresh() follows the alias and swaps the model atomically."""

    def __init__(self, name: str, alias: str, metrics: Metrics | None = None):
        self.name, self.alias = name, alias
        self.metrics = metrics or Metrics()
        self._lock = threading.Lock()
        self.version: str | None = None
        self.run_id: str | None = None
        self.model = None

    def refresh(self) -> None:
        try:
            current = mlflow.MlflowClient().get_model_version_by_alias(
                self.name, self.alias
            )
        except Exception as err:  # noqa: BLE001 - keep serving whatever is loaded
            log.warning("cannot read %s@%s: %s", self.name, self.alias, err)
            self.metrics.reloads.labels("failed").inc()
            return
        version = str(current.version)  # an int from some stores, a string from others
        if version == self.version:
            return
        try:
            model = mlflow.sklearn.load_model(f"models:/{self.name}/{version}")
        except Exception as err:  # noqa: BLE001
            log.error("cannot load %s v%s: %s", self.name, version, err)
            self.metrics.reloads.labels("failed").inc()
            return
        with self._lock:
            previous = self.version
            self.model, self.version, self.run_id = model, version, current.run_id
        m = self.metrics
        if previous is not None:
            m.info.remove(self.name, previous)
        m.info.labels(self.name, version).set(1)
        m.loaded.set(1)
        m.reloads.labels("loaded").inc()
        log.info("serving %s v%s (run %s)", self.name, version, current.run_id)

    def snapshot(self):
        with self._lock:
            return self.model, self.version, self.run_id


def create_app(reload_seconds: float | None = None) -> FastAPI:
    every = (
        float(os.environ.get("RELOAD_SECONDS", "60"))
        if reload_seconds is None
        else reload_seconds
    )
    _log_to_stderr()
    metrics = Metrics()
    champion = Champion(
        os.environ.get("MODEL_NAME", "titanic-survival"),
        os.environ.get("MODEL_ALIAS", "champion"),
        metrics,
    )

    @contextlib.asynccontextmanager
    async def lifespan(app: FastAPI):
        await asyncio.to_thread(champion.refresh)
        task = None
        if every > 0:

            async def follow():
                while True:
                    await asyncio.sleep(every)
                    await asyncio.to_thread(champion.refresh)

            task = asyncio.create_task(follow())
        yield
        if task:
            task.cancel()

    app = FastAPI(title="Titanic survival", version="1", lifespan=lifespan)
    app.state.champion = champion
    prediction_log = PredictionLog(metrics)
    app.state.prediction_log = prediction_log

    @app.middleware("http")
    async def measure(request: Request, call_next):
        start = time.perf_counter()
        response = await call_next(request)
        # "route", not "endpoint": Prometheus Operator sets endpoint (the port) on the target.
        route = request.scope["route"].path if request.scope.get("route") else "other"
        if route != "/metrics":
            metrics.requests.labels(route, str(response.status_code)).inc()
            metrics.latency.labels(route).observe(time.perf_counter() - start)
        return response

    @app.get("/metrics", include_in_schema=False)
    def prometheus() -> Response:
        return Response(
            generate_latest(metrics.registry), media_type=CONTENT_TYPE_LATEST
        )

    def loaded(request: Request):
        model, version, run_id = request.app.state.champion.snapshot()
        if model is None:
            raise HTTPException(503, f"no {champion.name}@{champion.alias} loaded yet")
        return model, version, run_id

    @app.get("/", include_in_schema=False)
    def root() -> RedirectResponse:
        """Homepage links the bare host: send people to the interactive docs."""
        return RedirectResponse("/docs")

    @app.get("/healthz")
    def healthz(request: Request) -> dict:
        _, version, _ = loaded(request)
        return {"status": "ok", "version": version}

    @app.get("/model")
    def model_info(request: Request) -> dict:
        _, version, run_id = loaded(request)
        return {
            "name": champion.name,
            "alias": champion.alias,
            "version": version,
            "run_id": run_id,
        }

    @app.post("/predict")
    def predict(body: PredictRequest, request: Request) -> dict:
        model, version, _ = loaded(request)
        rows = pd.DataFrame([p.model_dump() for p in body.passengers])[FEATURES]
        rows[["age", "fare"]] = rows[["age", "fare"]].astype(float)
        probability = model.predict_proba(rows)[:, 1]
        for p in probability:
            metrics.probability.observe(float(p))
            metrics.predictions.labels("true" if p >= 0.5 else "false").inc()
        prediction_log.add(
            [
                (
                    version,
                    x.pclass,
                    x.sex,
                    x.age,
                    x.sib_sp,
                    x.parch,
                    x.fare,
                    x.embarked,
                    float(p),
                    bool(p >= 0.5),
                )
                for x, p in zip(body.passengers, probability, strict=True)
            ]
        )
        return {
            "model": {"name": champion.name, "version": version},
            "predictions": [
                {"survived": bool(p >= 0.5), "probability": float(p)}
                for p in probability
            ],
        }

    return app
