"""REQ-027 / T-073 — Spec: specs/requirements.md#REQ-027 (criterion 2) for drift.py.

A throwaway PostgreSQL plays datasets-db with the exact bootstrap SQL of
kubernetes/apps/datasets-db/database.yaml; titanic.original is loaded with the load flow's own
code (datasets_db.load_object). The MLflow test uses the real server of test_train.
Skipped without Docker.
"""

import shutil
import subprocess
import time
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path

import numpy as np
import psycopg
import pytest
import yaml

import datasets_db
import drift
from test_train import as_prefect, raw, server  # noqa: F401 - pytest fixtures

DATABASE_YAML = Path(__file__).resolve().parents[2] / "datasets-db" / "database.yaml"
INSERT = (
    "INSERT INTO serving.predictions (created_at, model_version, pclass, sex, age, sib_sp, parch,"
    " fare, embarked, probability, survived) VALUES (%s, '1', %s, %s, %s, %s, %s, %s, %s, 0.5, true)"
)


@pytest.fixture(scope="module")
def pg():
    if not shutil.which("docker"):
        pytest.skip("docker not available")
    name = f"req027d-{uuid.uuid4().hex[:8]}"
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
        sql = yaml.safe_load(DATABASE_YAML.read_text())["spec"]["bootstrap"]["initdb"]
        with psycopg.connect(
            admin.replace("dbname=postgres", "dbname=datasets"), autocommit=True
        ) as conn:
            for statement in sql["postInitApplicationSQL"]:
                conn.execute(statement)
            conn.execute("ALTER ROLE reader LOGIN PASSWORD 'reader'")
        owner = f"host=127.0.0.1 port={port} dbname=datasets user=app password=app"
        with psycopg.connect(owner, autocommit=True) as conn:
            frame = raw(800).rename(
                columns={v: k for k, v in datasets_db.COLUMNS.items()}
            )
            datasets_db.load_object(
                conn,
                "titanic/titanic.csv",
                frame.to_csv(index=False).encode(),
                original=True,
            )
        yield {
            "owner": owner,
            "reader": owner.replace(
                "user=app password=app", "user=reader password=reader"
            ),
        }
    finally:
        subprocess.run(["docker", "rm", "-f", name], check=False, capture_output=True)


@pytest.fixture
def conn(pg):
    with psycopg.connect(pg["owner"], autocommit=True) as c:
        c.execute("TRUNCATE serving.predictions")
        c.execute("DROP TABLE IF EXISTS serving.drift")
        yield c


def predictions(
    conn, rows: int, shifted: bool = False, at: datetime | None = None, seed: int = 1
):
    """Passengers as the API stores them; shifted ones are old first-class women."""
    rng = np.random.default_rng(seed)
    at = at or datetime.now(UTC) - timedelta(minutes=5)
    with conn.cursor() as cur:
        for _ in range(rows):
            if shifted:
                values = (
                    1,
                    "female",
                    float(rng.normal(70, 3)),
                    0,
                    0,
                    float(rng.gamma(2, 15) + 200),
                    "C",
                )
            else:
                values = (int(rng.choice([1, 2, 3])), str(rng.choice(["male", "female"])),
                          float(np.clip(rng.normal(30, 12), 1, 80)), int(rng.integers(0, 3)),
                          int(rng.integers(0, 2)), float(rng.gamma(2, 15) + 1), str(rng.choice(["S", "C", "Q"])))  # fmt: skip
            cur.execute(INSERT, (at, *values))


def latest(conn) -> dict:
    cur = conn.execute("SELECT * FROM serving.drift ORDER BY id DESC LIMIT 1")
    return dict(zip([c.name for c in cur.description], cur.fetchone(), strict=True))


def test_same_distribution_is_not_drift(conn):
    predictions(conn, 200)
    result = drift.check(conn, log_report=lambda path, summary: "run-1")
    assert result["status"] == "ok" and result["dataset_drift"] is False
    row = latest(conn)
    assert row["status"] == "ok" and row["dataset_drift"] is False
    assert row["rows_current"] == 200 and row["rows_reference"] == 800
    assert set(row["columns"]) == set(drift.FEATURES)
    assert row["mlflow_run_id"] == "run-1"


def test_shifted_passengers_are_drift(conn):
    predictions(conn, 200, shifted=True)
    reports = []
    # The report lives in a temporary directory only while the callback runs.
    result = drift.check(
        conn,
        log_report=lambda path, summary: (
            reports.append((Path(path).read_text(), summary)) or "run-2"
        ),
    )
    assert result["dataset_drift"] is True
    row = latest(conn)
    assert row["dataset_drift"] is True and row["drifted_columns"] >= 3
    assert {"age", "sex", "fare"} <= {
        c for c, r in row["columns"].items() if r["drifted"]
    }
    html, summary = reports[0]
    assert "<html" in html[:500].lower()
    assert summary["dataset_drift"] is True


def test_too_few_rows_are_skipped(conn):
    predictions(conn, drift.MIN_ROWS - 1)
    logged = []
    result = drift.check(conn, log_report=lambda *a: logged.append(a))
    assert result["status"] == "skipped" and not logged
    row = latest(conn)
    assert (
        row["status"] == "skipped"
        and row["dataset_drift"] is None
        and row["rows_current"] == drift.MIN_ROWS - 1
    )


def test_only_the_window_counts(conn):
    predictions(
        conn,
        200,
        shifted=True,
        at=datetime.now(UTC) - timedelta(hours=drift.WINDOW_HOURS + 2),
    )
    predictions(conn, 200)
    result = drift.check(conn, log_report=lambda *a: "run-3")
    assert result["rows_current"] == 200 and result["dataset_drift"] is False


def test_grafana_reader_can_read_the_results(conn, pg):
    predictions(conn, 200)
    drift.check(conn, log_report=lambda *a: None)
    with psycopg.connect(pg["reader"]) as reader:
        assert reader.execute("SELECT count(*) FROM serving.drift").fetchone()[0] == 1


def test_report_goes_to_mlflow(conn, as_prefect):  # noqa: F811
    import mlflow

    predictions(conn, 200, shifted=True)
    result = drift.check(conn, log_report=drift.log_to_mlflow)
    run = mlflow.MlflowClient().get_run(result["mlflow_run_id"])
    assert run.data.metrics["drift_share"] == pytest.approx(result["drift_share"])
    assert run.data.metrics["dataset_drift"] == 1.0
    artifacts = [a.path for a in mlflow.MlflowClient().list_artifacts(run.info.run_id)]
    assert "drift-report.html" in artifacts
    experiment = mlflow.get_experiment(run.info.experiment_id)
    assert experiment.name == drift.EXPERIMENT
