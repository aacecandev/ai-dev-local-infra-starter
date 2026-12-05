"""REQ-013 — Spec: specs/requirements.md#REQ-013 (criteria 2-4) for titanic_model.py."""

import ast
from pathlib import Path

import numpy as np
import pandas as pd
import pytest

import titanic_model as tm


def frame(rows: int = 400, seed: int = 0) -> pd.DataFrame:
    """Titanic-shaped data where women and first class survive more, with missing values."""
    rng = np.random.default_rng(seed)
    sex = rng.choice(["male", "female"], rows)
    pclass = rng.choice([1, 2, 3], rows)
    survived = (
        rng.random(rows) < np.where(sex == "female", 0.75, 0.2) + (pclass == 1) * 0.15
    )
    age = rng.normal(30, 14, rows).clip(1, 80)
    age[rng.random(rows) < 0.2] = np.nan
    embarked = rng.choice(["S", "C", "Q", None], rows, p=[0.7, 0.2, 0.09, 0.01])
    return pd.DataFrame({
        "survived": survived.astype(int), "pclass": pclass, "sex": sex, "age": age,
        "sib_sp": rng.integers(0, 4, rows), "parch": rng.integers(0, 3, rows),
        "fare": rng.gamma(2, 15, rows), "embarked": embarked,
        "name": "x", "passenger_id": range(rows),
    })  # fmt: skip


def test_req_013_train_learns_and_reports_metrics():
    train, test = tm.split(frame())
    _, metrics = tm.train(train, test)
    assert set(metrics) == {"accuracy", "f1", "roc_auc"}
    assert metrics["roc_auc"] > 0.7  # sex and class carry real signal
    assert all(0.0 <= v <= 1.0 for v in metrics.values())


def test_req_013_split_is_stratified_and_reproducible():
    data = frame()
    a_train, a_test = tm.split(data)
    b_train, _ = tm.split(data)
    assert a_train.index.equals(b_train.index)
    assert len(a_test) == 80
    assert abs(a_test["survived"].mean() - data["survived"].mean()) < 0.02


def test_req_013_tstr_trains_on_one_frame_and_tests_on_another():
    synthetic, real = frame(seed=1), frame(seed=2)
    _, metrics = tm.train(synthetic, real)
    assert metrics["accuracy"] > 0.6


def test_req_013_model_handles_missing_and_unseen_values():
    train, test = tm.split(frame())
    model, _ = tm.train(train, test)
    odd = test.head(3).copy()
    odd["age"], odd["embarked"] = np.nan, "Z"
    assert len(model.predict(odd[tm.FEATURES])) == 3


def test_req_013_module_has_no_notebook_or_cluster_dependency():
    tree = ast.parse(Path(tm.__file__).read_text(encoding="utf-8"))
    imported = {
        (node.module or "").split(".")[0] if isinstance(node, ast.ImportFrom) else alias.name.split(".")[0]
        for node in ast.walk(tree) if isinstance(node, (ast.Import, ast.ImportFrom))
        for alias in node.names
    }  # fmt: skip
    assert imported <= {"__future__", "pandas", "sklearn", "mlflow"}, imported


@pytest.mark.parametrize("missing", ["survived", "sex"])
def test_req_013_missing_column_fails_loudly(missing):
    data = frame().drop(columns=missing)
    with pytest.raises(KeyError):
        tm.train(data, data)


@pytest.fixture(scope="module")
def mlflow_server():
    """MLflow 3.16.0 with basic auth (same image as the cluster) and a non-admin user."""
    import base64
    import json
    import shutil
    import subprocess
    import time
    import urllib.request
    import uuid

    if not shutil.which("docker"):
        pytest.skip("docker not available")
    name = f"req014-{uuid.uuid4().hex[:8]}"
    auth_ini = (
        "[mlflow]\\ndefault_permission = READ\\ndatabase_uri = sqlite:////tmp/auth.db\\n"
        "admin_username = admin\\nadmin_password = admin-password-1\\n"
        "authorization_function = mlflow.server.auth:authenticate_request_basic_auth\\n"
    )
    script = (
        f"printf '{auth_ini}' > /tmp/auth.ini && MLFLOW_AUTH_CONFIG_PATH=/tmp/auth.ini"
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
        token = base64.b64encode(b"admin:admin-password-1").decode()
        req = urllib.request.Request(
            f"{url}/api/2.0/mlflow/users/create",
            data=json.dumps(
                {"username": "jupyter", "password": "jupyter-password-1"}
            ).encode(),
            headers={
                "Authorization": f"Basic {token}",
                "Content-Type": "application/json",
            },
        )
        urllib.request.urlopen(req, timeout=10)
        yield url
    finally:
        subprocess.run(["docker", "rm", "-f", name], check=False, capture_output=True)


def test_req_014_log_to_mlflow_records_run_and_registers_model(
    mlflow_server, monkeypatch
):
    """As a non-admin user (like jupyter): logs params, metrics and the pipeline through the
    MLflow server (proxied artifacts, no S3 access) and registers titanic-survival."""
    mlflow = pytest.importorskip("mlflow")
    monkeypatch.setenv("MLFLOW_TRACKING_USERNAME", "jupyter")
    monkeypatch.setenv("MLFLOW_TRACKING_PASSWORD", "jupyter-password-1")
    mlflow.set_tracking_uri(mlflow_server)
    mlflow.set_experiment("titanic-test")
    train, test = tm.split(frame())
    model, metrics = tm.train(train, test)
    result = tm.log_to_mlflow(model, metrics, train, params={"data": "real"})

    run = mlflow.get_run(result["run_id"])
    assert run.data.metrics == pytest.approx(metrics)
    assert run.data.params["data"] == "real"
    assert run.data.params["n_estimators"] == "300"
    assert run.data.params["train_rows"] == str(len(train))
    version = mlflow.MlflowClient().get_model_version(
        tm.REGISTERED_MODEL, result["version"]
    )
    assert version.run_id == result["run_id"]
    loaded = mlflow.sklearn.load_model(
        f"models:/{tm.REGISTERED_MODEL}/{result['version']}"
    )
    assert (loaded.predict(test[tm.FEATURES]) == model.predict(test[tm.FEATURES])).all()
    second = tm.log_to_mlflow(model, metrics, train)
    assert (
        int(second["version"]) == int(result["version"]) + 1
    )  # each run adds a version


def test_req_014_mlflow_rejects_unauthenticated_clients(mlflow_server, monkeypatch):
    mlflow = pytest.importorskip("mlflow")
    monkeypatch.delenv("MLFLOW_TRACKING_USERNAME", raising=False)
    monkeypatch.delenv("MLFLOW_TRACKING_PASSWORD", raising=False)
    mlflow.set_tracking_uri(mlflow_server)
    with pytest.raises(
        mlflow.exceptions.MlflowException, match="401|Unauthorized|credentials"
    ):
        mlflow.set_experiment("titanic-anonymous")


def joined(real_rows: int = 400, synthetic_rows: int = 300) -> pd.DataFrame:
    real = frame(real_rows, seed=0).assign(source="original")
    synthetic = frame(synthetic_rows, seed=1).assign(source="titanic/synthetic/a.csv")
    return pd.concat([real, synthetic], ignore_index=True)


def test_req_028_test_rows_are_real_and_fixed():
    data = joined()
    _, test = tm.split_joined(data)
    assert set(test["source"]) == {"original"}
    _, expected = tm.split(data[data["source"] == "original"])
    assert sorted(test["passenger_id"]) == sorted(expected["passenger_id"])
    # More synthetic rows do not move the test set.
    _, again = tm.split_joined(joined(synthetic_rows=900))
    assert sorted(again["passenger_id"]) == sorted(test["passenger_id"])


def test_req_028_train_is_joined_minus_the_test_rows():
    data = joined()
    train, test = tm.split_joined(data)
    real = data[data["source"] == "original"]
    train_real = train[train["source"] == "original"]
    assert len(train_real) + len(test) == len(real)
    assert not set(train_real["passenger_id"]) & set(test["passenger_id"])
    assert (train["source"] != "original").sum() == (data["source"] != "original").sum()


def test_req_028_real_only_joined_matches_the_old_split():
    data = frame().assign(source="original")
    train, test = tm.split_joined(data)
    old_train, old_test = tm.split(data)
    assert sorted(test["passenger_id"]) == sorted(old_test["passenger_id"])
    assert sorted(train["passenger_id"]) == sorted(old_train["passenger_id"])
