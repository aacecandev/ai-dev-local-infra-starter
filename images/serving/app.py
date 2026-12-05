"""REQ-025 / T-067 — inference API for the Titanic champion.

Spec: specs/requirements.md#REQ-025. Serves the version of `titanic-survival` that holds the
alias `champion` in MLflow (set by the training flow, REQ-021). The model is loaded at start and
the alias is checked every RELOAD_SECONDS: when it moves, the new version is loaded and swapped
in, so a new champion needs no restart. A failed check keeps serving the loaded version.

Settings (environment): MLFLOW_TRACKING_URI, MLFLOW_TRACKING_USERNAME/PASSWORD (user `serving`,
READ on the model), MODEL_NAME (titanic-survival), MODEL_ALIAS (champion), RELOAD_SECONDS (60).
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
import os
import threading
from typing import Annotated, Literal

import mlflow
import mlflow.sklearn
import pandas as pd
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import RedirectResponse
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


class Champion:
    """The loaded champion; refresh() follows the alias and swaps the model atomically."""

    def __init__(self, name: str, alias: str):
        self.name, self.alias = name, alias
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
            return
        version = str(current.version)  # an int from some stores, a string from others
        if version == self.version:
            return
        try:
            model = mlflow.sklearn.load_model(f"models:/{self.name}/{version}")
        except Exception as err:  # noqa: BLE001
            log.error("cannot load %s v%s: %s", self.name, version, err)
            return
        with self._lock:
            self.model, self.version, self.run_id = model, version, current.run_id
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
    champion = Champion(
        os.environ.get("MODEL_NAME", "titanic-survival"),
        os.environ.get("MODEL_ALIAS", "champion"),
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
        return {
            "model": {"name": champion.name, "version": version},
            "predictions": [
                {"survived": bool(p >= 0.5), "probability": float(p)}
                for p in probability
            ],
        }

    return app
