"""REQ-027 / T-072 — Spec: specs/requirements.md#REQ-027 (criterion 1).

A throwaway PostgreSQL plays datasets-db with the exact bootstrap SQL of
kubernetes/apps/datasets-db/database.yaml. Skipped without Docker.
"""

import shutil
import subprocess
import time
import uuid

import psycopg
import pytest
import yaml
from fastapi.testclient import TestClient
from test_app import PASSENGER, champion, metric, register

from conftest import ROOT


def bootstrap_sql() -> list[str]:
    docs = yaml.safe_load(
        (ROOT / "kubernetes/apps/datasets-db/database.yaml").read_text()
    )
    return docs["spec"]["bootstrap"]["initdb"]["postInitApplicationSQL"]


@pytest.fixture(scope="module")
def pg():
    if not shutil.which("docker"):
        pytest.skip("docker not available")
    name = f"req027-{uuid.uuid4().hex[:8]}"
    subprocess.run(
        ["docker", "run", "-d", "--rm", "--name", name, "-e", "POSTGRES_PASSWORD=pw",
         "-p", "127.0.0.1::5432", "postgres:17-alpine"],
        check=True, capture_output=True,
    )  # fmt: skip
    try:
        port = subprocess.run(
            ["docker", "port", name, "5432/tcp"], check=True, capture_output=True, text=True
        ).stdout.split(":")[-1].strip()  # fmt: skip
        admin = f"host=127.0.0.1 port={port} user=postgres password=pw dbname=postgres"
        for _ in range(60):
            try:
                with psycopg.connect(admin, autocommit=True) as conn:
                    conn.execute("SELECT 1")
                break
            except psycopg.OperationalError:
                time.sleep(1)
        with psycopg.connect(admin, autocommit=True) as conn:
            conn.execute("CREATE ROLE app LOGIN PASSWORD 'app'")
            conn.execute("CREATE DATABASE datasets OWNER app")
        with psycopg.connect(
            admin.replace("dbname=postgres", "dbname=datasets"), autocommit=True
        ) as conn:
            for sql in bootstrap_sql():
                conn.execute(sql)
            # What CNPG's managed roles add on top of the bootstrap.
            for role in ("serving", "reader", "jupyter"):
                conn.execute(f"ALTER ROLE {role} LOGIN PASSWORD '{role}'")
        yield {
            "port": port,
            "owner": f"host=127.0.0.1 port={port} dbname=datasets user=app password=app",
        }
    finally:
        subprocess.run(["docker", "rm", "-f", name], check=False, capture_output=True)


@pytest.fixture
def as_serving(pg, monkeypatch):
    with psycopg.connect(pg["owner"], autocommit=True) as conn:
        conn.execute("TRUNCATE serving.predictions")
    for key, value in {"PGHOST": "127.0.0.1", "PGPORT": pg["port"], "PGDATABASE": "datasets",
                       "PGUSER": "serving", "PGPASSWORD": "serving", "PGSSLMODE": "disable"}.items():  # fmt: skip
        monkeypatch.setenv(key, value)
    return pg


def rows(pg) -> list[tuple]:
    with psycopg.connect(pg["owner"]) as conn:
        return conn.execute(
            "SELECT model_version, pclass, sex, age, sib_sp, parch, fare, embarked, probability, survived"
            " FROM serving.predictions ORDER BY id"
        ).fetchall()


def test_predictions_are_stored(tracking, as_serving):
    import app

    version, _ = register()
    champion(tracking, version)
    application = app.create_app(reload_seconds=0)
    with TestClient(application) as c:
        second = {
            **PASSENGER,
            "sex": "male",
            "pclass": 3,
            "age": None,
            "fare": None,
            "embarked": None,
        }
        body = c.post("/predict", json={"passengers": [PASSENGER, second]}).json()
        application.state.prediction_log.flush()
        stored = rows(as_serving)
        assert len(stored) == 2
        assert stored[0][:8] == (version, 1, "female", 29.0, 0, 0, 80.0, "S")
        assert stored[1][:8] == (version, 3, "male", None, 0, 0, None, None)
        assert [r[8] for r in stored] == pytest.approx(
            [p["probability"] for p in body["predictions"]]
        )
        assert [r[9] for r in stored] == [p["survived"] for p in body["predictions"]]
        assert (
            metric(
                c.get("/metrics").text,
                "serving_prediction_log_rows_total",
                outcome="stored",
            )
            == 2
        )


def test_serving_role_can_only_insert(as_serving):
    serving = f"host=127.0.0.1 port={as_serving['port']} dbname=datasets user=serving password=serving"
    with (
        psycopg.connect(serving) as conn,
        pytest.raises(psycopg.errors.InsufficientPrivilege),
    ):
        conn.execute("SELECT * FROM serving.predictions")
    with (
        psycopg.connect(serving) as conn,
        pytest.raises(psycopg.errors.InsufficientPrivilege),
    ):
        conn.execute("DELETE FROM serving.predictions")
    with (
        psycopg.connect(serving) as conn,
        pytest.raises(psycopg.errors.InsufficientPrivilege),
    ):
        conn.execute("SELECT * FROM titanic.loads")


def test_a_database_outage_never_fails_predict(tracking, monkeypatch):
    import app

    version, _ = register()
    champion(tracking, version)
    for key, value in {"PGHOST": "127.0.0.1", "PGPORT": "9", "PGDATABASE": "datasets",
                       "PGUSER": "serving", "PGPASSWORD": "x", "PGCONNECT_TIMEOUT": "1"}.items():  # fmt: skip
        monkeypatch.setenv(key, value)
    application = app.create_app(reload_seconds=0)
    with TestClient(application) as c:
        assert c.post("/predict", json={"passengers": [PASSENGER]}).status_code == 200
        application.state.prediction_log.flush()
        assert (
            metric(
                c.get("/metrics").text,
                "serving_prediction_log_rows_total",
                outcome="dropped",
            )
            == 1
        )


def test_no_database_configured_stores_nothing(tracking, monkeypatch):
    import app

    monkeypatch.delenv("PGHOST", raising=False)
    version, _ = register()
    champion(tracking, version)
    application = app.create_app(reload_seconds=0)
    with TestClient(application) as c:
        assert c.post("/predict", json={"passengers": [PASSENGER]}).status_code == 200
        assert not application.state.prediction_log.enabled
