"""REQ-021 — Spec: specs/requirements.md#REQ-021 (criteria 2-5) for train.py.

A throwaway MLflow 3.16.0 with basic auth (the cluster image); users and the shared model are
created by the same ensure_users.py the mlflow-users Job runs; training runs as `prefect`.
"""

import importlib.util
import shutil
import subprocess
import time
import urllib.request
import uuid
from pathlib import Path

import numpy as np
import pandas as pd
import pytest

mlflow = pytest.importorskip("mlflow")

import titanic_model as tm
import train

USERS = Path(__file__).resolve().parents[2] / "mlflow" / "users" / "ensure_users.py"


@pytest.fixture(scope="module")
def server():
    if not shutil.which("docker"):
        pytest.skip("docker not available")
    name = f"req021-{uuid.uuid4().hex[:8]}"
    ini = (
        "[mlflow]\\ndefault_permission = READ\\ndatabase_uri = sqlite:////tmp/auth.db\\n"
        "admin_username = admin\\nadmin_password = admin-password-1\\n"
        "authorization_function = mlflow.server.auth:authenticate_request_basic_auth\\n"
    )
    script = (
        f"printf '{ini}' > /tmp/auth.ini && MLFLOW_AUTH_CONFIG_PATH=/tmp/auth.ini"
        " mlflow server --host 0.0.0.0 --port 5000 --backend-store-uri sqlite:////tmp/m.db"
        " --artifacts-destination /tmp/art --serve-artifacts --app-name basic-auth"
    )
    subprocess.run(
        ["docker", "run", "-d", "--rm", "--name", name, "-e", "MLFLOW_FLASK_SERVER_SECRET_KEY=x",
         "-p", "127.0.0.1::5000", "burakince/mlflow:3.16.0", "sh", "-c", script],
        check=True, capture_output=True,
    )  # fmt: skip
    try:
        port = (
            subprocess.run(
                ["docker", "port", name, "5000/tcp"],
                check=True,
                capture_output=True,
                text=True,
            )
            .stdout.split(":")[-1]
            .strip()
        )
        url = f"http://127.0.0.1:{port}"
        for _ in range(90):
            try:
                urllib.request.urlopen(f"{url}/health", timeout=2)
                break
            except OSError:
                time.sleep(1)
        yield url
    finally:
        subprocess.run(["docker", "rm", "-f", name], check=False, capture_output=True)


@pytest.fixture(scope="module")
def as_prefect(server):
    """Users and model as the mlflow-users Job makes them; then log in as prefect."""
    spec = importlib.util.spec_from_file_location("ensure_users", USERS)
    users = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(users)
    mp = pytest.MonkeyPatch()
    for key, value in {
        "MLFLOW_URL": server,
        "MLFLOW_ADMIN_USERNAME": "admin",
        "MLFLOW_ADMIN_PASSWORD": "admin-password-1",
        "MLFLOW_USERS": "jupyter prefect",
        "JUPYTER_USERNAME": "jupyter",
        "JUPYTER_PASSWORD": "jupyter-password-1",
        "PREFECT_USERNAME": "prefect",
        "PREFECT_PASSWORD": "prefect-password-1",
        "MLFLOW_MODELS": tm.REGISTERED_MODEL,
        "MLFLOW_MODEL_EDITORS": "jupyter prefect",
    }.items():
        mp.setenv(key, value)
    users.main()
    mp.setenv("MLFLOW_TRACKING_USERNAME", "prefect")
    mp.setenv("MLFLOW_TRACKING_PASSWORD", "prefect-password-1")
    mlflow.set_tracking_uri(server)
    yield mlflow.MlflowClient()
    mp.undo()


def raw(rows: int = 600, seed: int = 0, signal: bool = True) -> pd.DataFrame:
    """titanic.original-shaped rows; with signal=False the label is noise."""
    rng = np.random.default_rng(seed)
    sex = rng.choice(["male", "female"], rows)
    pclass = rng.choice([1, 2, 3], rows)
    p = (
        np.where(sex == "female", 0.8, 0.15) + (pclass == 1) * 0.1
        if signal
        else np.full(rows, 0.4)
    )
    return pd.DataFrame({
        "passenger_id": range(1, rows + 1), "survived": (rng.random(rows) < p).astype(int),
        "pclass": pclass, "name": "Doe, Mr. X", "sex": sex,
        "age": rng.normal(30, 12, rows).clip(1, 80), "sib_sp": rng.integers(0, 3, rows),
        "parch": rng.integers(0, 2, rows), "ticket": "T", "fare": rng.gamma(2, 15, rows) + 1,
        "cabin": None, "embarked": rng.choice(["S", "C", "Q"], rows),
    })  # fmt: skip


def champion(client):
    return client.get_model_version_by_alias(
        tm.REGISTERED_MODEL, train.CHAMPION
    ).version


def test_req_021_first_version_becomes_champion(as_prefect):
    result = train.train_and_promote(raw(), trigger="test")
    assert result["champion_before"] is None
    assert result["promoted"] is True
    assert champion(as_prefect) == result["version"]
    run = as_prefect.get_run(result["run_id"])
    assert run.data.params["cleaning"] == "titanic_eda.clean"
    assert run.data.params["trigger"] == "test"
    assert as_prefect.get_experiment(run.info.experiment_id).name == train.EXPERIMENT


def test_req_021_worse_version_keeps_the_champion(as_prefect, monkeypatch):
    """Same data as the champion, but a trivial classifier (ROC AUC 0.5) is trained."""
    from sklearn.dummy import DummyClassifier
    from sklearn.pipeline import Pipeline

    before = champion(as_prefect)
    real_pipeline = tm.build_pipeline
    monkeypatch.setattr(
        tm,
        "build_pipeline",
        lambda random_state=tm.RANDOM_STATE: Pipeline(
            [
                ("preprocess", real_pipeline(random_state).named_steps["preprocess"]),
                ("model", DummyClassifier(strategy="most_frequent")),
            ]
        ),
    )
    monkeypatch.setattr(tm, "log_to_mlflow", _log_any_model)
    result = train.train_and_promote(raw(), trigger="test")
    assert result["promoted"] is False
    assert result["metrics"][train.METRIC] < result["champion_before"]
    assert champion(as_prefect) == before
    assert int(result["version"]) == int(before) + 1  # still registered, not promoted


def _log_any_model(model, metrics, train_frame, params=None, run_name=None, **_):
    """log_to_mlflow for a pipeline without a random forest (the dummy model)."""
    from mlflow.models import infer_signature

    example = train_frame[tm.FEATURES].head(5)
    with mlflow.start_run(run_name=run_name) as run:
        mlflow.log_params(params or {})
        mlflow.log_metrics(metrics)
        info = mlflow.sklearn.log_model(
            model,
            name="model",
            signature=infer_signature(example, model.predict(example)),
            registered_model_name=tm.REGISTERED_MODEL,
            skops_trusted_types=tm.SKOPS_TRUSTED_TYPES,
        )
    return {"run_id": run.info.run_id, "version": str(info.registered_model_version)}


def test_req_021_better_version_takes_the_champion(as_prefect):
    """Same data as the champion's but a champion trained on noise is beaten."""
    noisy = train.train_and_promote(raw(signal=False, seed=2), trigger="test")
    as_prefect.set_registered_model_alias(
        tm.REGISTERED_MODEL, train.CHAMPION, noisy["version"]
    )
    result = train.train_and_promote(raw(seed=3), trigger="test")
    assert result["promoted"] is True
    assert result["metrics"][train.METRIC] > result["champion_before"]
    assert champion(as_prefect) == result["version"]


def test_req_021_champion_loads_and_predicts(as_prefect):
    model = mlflow.sklearn.load_model(f"models:/{tm.REGISTERED_MODEL}@{train.CHAMPION}")
    assert len(model.predict(raw(10, seed=4)[tm.FEATURES])) == 10


def test_req_021_load_starts_training_only_when_the_original_changed(monkeypatch):
    import datasets_db
    import titanic

    started = []
    monkeypatch.setattr(titanic, "s3_client", lambda: None)
    monkeypatch.setattr(
        titanic, "get_run_logger", lambda: __import__("logging").getLogger("t")
    )

    class Conn:
        def __enter__(self):
            return self

        def __exit__(self, *_):
            return False

    monkeypatch.setattr(datasets_db, "connect", Conn)
    monkeypatch.setattr(
        "prefect.deployments.run_deployment",
        lambda name, parameters, timeout: started.append((name, parameters, timeout)),
    )
    for done, expected in (
        ({"original": 0, "synthetic": 1, "skipped": 1}, []),
        ({"original": 1, "synthetic": 0, "skipped": 0},
         [("titanic-train/titanic-train", {"trigger": "new-data"}, 0)]),
    ):  # fmt: skip
        started.clear()
        monkeypatch.setattr(datasets_db, "load_bucket", lambda *a, d=done: d)
        titanic.load_titanic_db.fn()
        assert started == expected
