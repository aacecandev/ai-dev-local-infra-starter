"""REQ-025 / T-067 — Spec: specs/requirements.md#REQ-025 (criterion 2)."""

import mlflow
import numpy as np
import pandas as pd
import pytest
from fastapi.testclient import TestClient

import titanic_model as tm

PASSENGER = {
    "pclass": 1,
    "sex": "female",
    "age": 29.0,
    "sib_sp": 0,
    "parch": 0,
    "fare": 80.0,
    "embarked": "S",
}


def frame(rows: int = 400, seed: int = 0) -> pd.DataFrame:
    """Titanic-like rows where women in first class mostly survive."""
    rng = np.random.default_rng(seed)
    out = pd.DataFrame({
        "pclass": rng.integers(1, 4, rows),
        "sex": rng.choice(["male", "female"], rows),
        "age": rng.uniform(1, 70, rows),
        "sib_sp": rng.integers(0, 3, rows),
        "parch": rng.integers(0, 3, rows),
        "fare": rng.uniform(5, 200, rows),
        "embarked": rng.choice(["C", "Q", "S"], rows),
    })  # fmt: skip
    out["survived"] = ((out["sex"] == "female") & (out["pclass"] < 3)).astype(int)
    return out


def register(seed: int = 0) -> tuple[str, object]:
    train, test = tm.split(frame(seed=seed))
    model, metrics = tm.train(train, test)
    return tm.log_to_mlflow(model, metrics, train)["version"], model


def champion(client, version: str) -> None:
    client.set_registered_model_alias(tm.REGISTERED_MODEL, "champion", version)


def api():
    import app

    return TestClient(app.create_app(reload_seconds=0))


def test_without_champion_not_ready(tracking):
    register()
    with api() as c:
        assert c.get("/healthz").status_code == 503
        assert c.post("/predict", json={"passengers": [PASSENGER]}).status_code == 503


def test_serves_the_champion(tracking):
    version, model = register()
    champion(tracking, version)
    with api() as c:
        assert c.get("/healthz").status_code == 200
        info = c.get("/model").json()
        assert (
            info["name"] == tm.REGISTERED_MODEL
            and info["version"] == version
            and info["run_id"]
        )
        second = {
            **PASSENGER,
            "sex": "male",
            "pclass": 3,
            "age": None,
            "fare": None,
            "embarked": None,
        }
        r = c.post("/predict", json={"passengers": [PASSENGER, second]})
        assert r.status_code == 200
        body = r.json()
        assert body["model"] == {"name": tm.REGISTERED_MODEL, "version": version}
        expected = model.predict_proba(pd.DataFrame([PASSENGER, second])[tm.FEATURES])[
            :, 1
        ]
        got = [p["probability"] for p in body["predictions"]]
        assert got == pytest.approx(list(expected))
        assert [p["survived"] for p in body["predictions"]] == [
            bool(x >= 0.5) for x in expected
        ]


def test_normalizes_text_like_the_cleaning(tracking):
    version, _ = register()
    champion(tracking, version)
    with api() as c:
        plain = c.post("/predict", json={"passengers": [PASSENGER]}).json()[
            "predictions"
        ]
        shouted = c.post(
            "/predict",
            json={"passengers": [{**PASSENGER, "sex": " FEMALE ", "embarked": "s"}]},
        )
        assert shouted.status_code == 200 and shouted.json()["predictions"] == plain


@pytest.mark.parametrize(
    "change",
    [
        {"pclass": 4},
        {"sex": "x"},
        {"age": -1},
        {"embarked": "X"},
        {"sib_sp": None},
        {"fare": "abc"},
    ],
)
def test_rejects_invalid_passengers(tracking, change):
    version, _ = register()
    champion(tracking, version)
    with api() as c:
        assert (
            c.post(
                "/predict", json={"passengers": [{**PASSENGER, **change}]}
            ).status_code
            == 422
        )
        missing = {k: v for k, v in PASSENGER.items() if k != "pclass"}
        assert c.post("/predict", json={"passengers": [missing]}).status_code == 422
        assert c.post("/predict", json={"passengers": []}).status_code == 422


def test_follows_the_alias_without_restart(tracking):
    import app

    v1, _ = register(seed=0)
    champion(tracking, v1)
    application = app.create_app(reload_seconds=0)
    with TestClient(application) as c:
        assert c.get("/model").json()["version"] == v1
        v2, _ = register(seed=1)
        champion(tracking, v2)
        application.state.champion.refresh()
        assert c.get("/model").json()["version"] == v2


def test_keeps_serving_when_a_reload_fails(tracking, monkeypatch):
    import app

    v1, _ = register()
    champion(tracking, v1)
    application = app.create_app(reload_seconds=0)
    with TestClient(application) as c:

        def broken(*args, **kwargs):
            raise mlflow.exceptions.MlflowException("registry unavailable")

        monkeypatch.setattr(mlflow.MlflowClient, "get_model_version_by_alias", broken)
        application.state.champion.refresh()
        assert c.get("/healthz").status_code == 200
        assert c.get("/model").json()["version"] == v1
        assert c.post("/predict", json={"passengers": [PASSENGER]}).status_code == 200


def test_root_leads_to_the_docs(tracking):
    with api() as c:
        r = c.get("/", follow_redirects=False)
        assert r.status_code == 307 and r.headers["location"] == "/docs"


def metric(text: str, sample_name: str, **labels) -> float:
    """Value of one Prometheus sample in a /metrics text, 0 when absent."""
    for line in text.splitlines():
        if line.startswith("#") or not line.startswith(sample_name):
            continue
        head, _, value = line.rpartition(" ")
        sample, _, rest = head.partition("{")
        if sample != sample_name:
            continue
        found = dict(
            part.split("=", 1) for part in rest.rstrip("}").split(",") if "=" in part
        )
        if all(found.get(k) == f'"{v}"' for k, v in labels.items()):
            return float(value)
    return 0.0


def test_metrics_describe_requests_model_and_predictions(tracking):
    version, _ = register()
    champion(tracking, version)
    with api() as c:
        c.post("/predict", json={"passengers": [PASSENGER, PASSENGER]})
        c.post("/predict", json={"passengers": [{**PASSENGER, "pclass": 9}]})
        text = c.get("/metrics").text
        assert (
            metric(text, "serving_requests_total", route="/predict", status="200") == 1
        )
        assert (
            metric(text, "serving_requests_total", route="/predict", status="422") == 1
        )
        assert (
            metric(text, "serving_request_duration_seconds_count", route="/predict")
            == 2
        )
        assert metric(text, "serving_model_loaded") == 1
        assert (
            metric(
                text, "serving_model_info", name=tm.REGISTERED_MODEL, version=version
            )
            == 1
        )
        assert metric(text, "serving_model_reloads_total", outcome="loaded") == 1
        assert metric(text, "serving_prediction_probability_count") == 2
        assert metric(text, "serving_predictions_total", survived="true") == 2


def test_metrics_without_champion_and_failed_reloads(tracking, monkeypatch):
    import app

    register()
    application = app.create_app(reload_seconds=0)
    with TestClient(application) as c:
        assert metric(c.get("/metrics").text, "serving_model_loaded") == 0

        def broken(*args, **kwargs):
            raise mlflow.exceptions.MlflowException("registry unavailable")

        monkeypatch.setattr(mlflow.MlflowClient, "get_model_version_by_alias", broken)
        application.state.champion.refresh()
        text = c.get("/metrics").text
        assert metric(text, "serving_model_reloads_total", outcome="failed") == 2


def test_reloads_are_logged(tracking):
    import logging

    import app

    app.create_app(reload_seconds=0)
    logger = logging.getLogger("serving")
    assert logger.getEffectiveLevel() <= logging.INFO
    assert logger.handlers or logging.getLogger().handlers


def test_no_label_prometheus_sets_on_the_target(tracking):
    """Target labels set by Prometheus (Operator) would rename ours to exported_<name>."""
    import re

    reserved = {
        "endpoint",
        "instance",
        "job",
        "namespace",
        "pod",
        "service",
        "container",
    }
    version, _ = register()
    champion(tracking, version)
    with api() as c:
        c.post("/predict", json={"passengers": [PASSENGER]})
        labels = set(re.findall(r"[{,](\w+)=", c.get("/metrics").text))
    assert not labels & reserved, labels & reserved
