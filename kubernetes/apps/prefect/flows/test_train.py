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
        else:
            pytest.fail(f"MLflow test server {name} did not start")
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


def joined(real=None, synthetic=None) -> pd.DataFrame:
    """titanic.joined-shaped rows: the original plus an optional synthetic batch."""
    parts = [(raw() if real is None else real).assign(source="original")]
    if synthetic is not None:
        parts.append(synthetic.assign(source="titanic/synthetic/a.csv"))
    return pd.concat(parts, ignore_index=True)


def champion(client):
    return client.get_model_version_by_alias(
        tm.REGISTERED_MODEL, train.CHAMPION
    ).version


@pytest.fixture
def no_champion(as_prefect, monkeypatch):
    """Each test starts without a champion (tests do not depend on each other's order).

    Deleting an alias needs more than EDIT (MLflow answers 403 to prefect), so the admin does it.
    """
    from mlflow.exceptions import MlflowException

    with monkeypatch.context() as admin:
        admin.setenv("MLFLOW_TRACKING_USERNAME", "admin")
        admin.setenv("MLFLOW_TRACKING_PASSWORD", "admin-password-1")
        try:
            mlflow.MlflowClient().delete_registered_model_alias(
                tm.REGISTERED_MODEL, train.CHAMPION
            )
        except MlflowException as err:
            if err.error_code not in train.MISSING_ALIAS:
                raise
    return as_prefect


@pytest.fixture
def dummy_model(monkeypatch):
    """Make tm.train fit a trivial classifier (ROC AUC 0.5) and log it like the real one."""
    from sklearn.dummy import DummyClassifier
    from sklearn.pipeline import Pipeline

    real_pipeline = tm.build_pipeline

    def use_dummy():
        monkeypatch.setattr(
            tm,
            "build_pipeline",
            lambda random_state=tm.RANDOM_STATE: Pipeline(
                [
                    (
                        "preprocess",
                        real_pipeline(random_state).named_steps["preprocess"],
                    ),
                    ("model", DummyClassifier(strategy="most_frequent")),
                ]
            ),
        )
        monkeypatch.setattr(tm, "log_to_mlflow", _log_any_model)

    return use_dummy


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


def test_req_021_first_version_becomes_champion(no_champion):
    result = train.train_and_promote(joined(), trigger="test")
    assert result["champion_before"] is None
    assert result["promoted"] is True
    assert champion(no_champion) == result["version"]
    run = no_champion.get_run(result["run_id"])
    assert run.data.params["cleaning"] == "titanic_eda.clean_joined"
    assert run.data.params["trigger"] == "test"
    assert run.data.params["data_sha256"] == train.data_fingerprint(joined())
    assert run.data.params["test_sha256"] == result["test_sha256"]
    assert run.data.params["data"] == "titanic.joined"
    assert no_champion.get_experiment(run.info.experiment_id).name == train.EXPERIMENT
    model = mlflow.sklearn.load_model(f"models:/{tm.REGISTERED_MODEL}@{train.CHAMPION}")
    assert len(model.predict(raw(10, seed=4)[tm.FEATURES])) == 10


def test_req_021_worse_version_on_the_same_data_keeps_the_champion(
    no_champion, dummy_model
):
    first = train.train_and_promote(joined(), trigger="test")
    dummy_model()
    result = train.train_and_promote(joined(), trigger="test")
    assert result["promoted"] is False
    assert result["metrics"][train.METRIC] < result["champion_before"][train.METRIC]
    assert champion(no_champion) == first["version"]
    assert (
        int(result["version"]) == int(first["version"]) + 1
    )  # registered, not promoted


def test_req_021_better_version_on_the_same_data_takes_the_champion(
    no_champion, dummy_model, monkeypatch
):
    real_build, real_log = tm.build_pipeline, tm.log_to_mlflow
    dummy_model()  # the champion is a trivial classifier
    weak = train.train_and_promote(joined(), trigger="test")
    monkeypatch.setattr(tm, "build_pipeline", real_build)  # back to the real pipeline
    monkeypatch.setattr(tm, "log_to_mlflow", real_log)
    assert champion(no_champion) == weak["version"]
    result = train.train_and_promote(joined(), trigger="test")
    assert result["promoted"] is True
    assert result["metrics"][train.METRIC] > result["champion_before"][train.METRIC]
    assert champion(no_champion) == result["version"]


def test_req_028_new_real_data_takes_the_champion(no_champion, dummy_model):
    """The original rows changed, so the test set changed: scores are not comparable."""
    train.train_and_promote(joined(raw(seed=5)), trigger="test")
    dummy_model()
    result = train.train_and_promote(joined(raw(seed=6)), trigger="test")
    assert result["champion_before"]["test_sha256"] != result["test_sha256"]
    assert result["promoted"] is True
    assert champion(no_champion) == result["version"]


def test_req_028_synthetic_rows_promote_only_when_they_improve(no_champion):
    """Same real test set: noisy synthetic rows (random labels) must not take the champion."""
    first = train.train_and_promote(joined(), trigger="test")
    noise = raw(600, seed=9, signal=False)
    result = train.train_and_promote(joined(synthetic=noise), trigger="test")
    assert result["test_sha256"] == first["test_sha256"]
    assert result["champion_before"]["data_sha256"] != train.data_fingerprint(
        joined(synthetic=noise)
    )
    assert result["promoted"] is (
        result["metrics"][train.METRIC] > first["metrics"][train.METRIC]
    )
    assert result["promoted"] is False
    assert champion(no_champion) == first["version"]
    run = no_champion.get_run(result["run_id"])
    assert run.data.params["synthetic_rows"] == "600"


def test_req_021_a_server_error_fails_instead_of_promoting():
    from mlflow.exceptions import MlflowException

    class Client:
        def get_model_version_by_alias(self, name, alias):
            raise MlflowException("boom", error_code="INTERNAL_ERROR")

    with pytest.raises(MlflowException, match="boom"):
        train.current_champion(Client(), tm.REGISTERED_MODEL)


@pytest.mark.parametrize(
    ("champion_info", "score", "expected"),
    [
        (None, 0.5, True),
        ({"roc_auc": 0.8, "test_sha256": "same"}, 0.9, True),
        ({"roc_auc": 0.8, "test_sha256": "same"}, 0.8, False),
        ({"roc_auc": 0.8, "test_sha256": "same"}, 0.7, False),
        ({"roc_auc": 0.8, "test_sha256": "older"}, 0.7, True),
        (
            {"roc_auc": 0.8, "test_sha256": None},
            0.7,
            True,
        ),  # champion from before REQ-028
        ({"roc_auc": None, "test_sha256": "same"}, 0.7, True),
    ],
)
def test_req_028_should_promote(champion_info, score, expected):
    assert train.should_promote(champion_info, {"roc_auc": score}, "same") is expected


def test_req_021_flow_wires_login_data_and_training(monkeypatch):
    calls = []
    monkeypatch.setattr(train, "mlflow_login", lambda: calls.append("login"))
    monkeypatch.setattr(train, "read_joined", lambda: calls.append("read") or "frame")
    monkeypatch.setattr(
        train, "get_run_logger", lambda: __import__("logging").getLogger("t")
    )

    def fake_train(raw, trigger, run_id):
        calls.append(("train", raw, trigger))
        return {"version": "3", "metrics": {"roc_auc": 0.9}, "champion_before": None,
                "promoted": True, "run_id": "r"}  # fmt: skip

    monkeypatch.setattr(train, "train_and_promote", fake_train)
    assert train.train_titanic.fn(trigger="new-data")["version"] == "3"
    assert calls == ["login", "read", ("train", "frame", "new-data")]


# REQ-021's "train only when the original changed" became REQ-028's "train when the original or
# synthetic rows changed": test_titanic.py::test_req_028_load_rebuilds_joined_and_retrains_when_it_changed.
