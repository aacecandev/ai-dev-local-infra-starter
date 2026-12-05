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


@pytest.fixture
def tracking(tmp_path, monkeypatch):
    monkeypatch.setenv("MLFLOW_TRACKING_URI", f"sqlite:///{tmp_path}/mlflow.db")
    monkeypatch.chdir(tmp_path)  # artifacts under ./mlruns
    mlflow.set_tracking_uri(f"sqlite:///{tmp_path}/mlflow.db")
    mlflow.set_experiment("serving-tests")
    yield mlflow.MlflowClient()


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
