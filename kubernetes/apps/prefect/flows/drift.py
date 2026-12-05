"""REQ-027 / T-073 — titanic-drift: do the passengers the API sees still look like the training data?

Spec: specs/requirements.md#REQ-027. Compares the inputs of the last WINDOW_HOURS stored by the
inference API (`serving.predictions`) with `titanic.original` cleaned exactly as for training
(`titanic_eda.clean`), one Evidently test per feature (K-S for numbers, chi-square or Z-test for
categories; drift when p < 0.05) and dataset drift when at least half of the features drift.
Each run adds a row to `serving.drift` (Grafana reads it as `reader`) and, unless skipped for too
few rows, logs the HTML report and its numbers to MLflow (experiment `titanic-monitoring`).
"""

from __future__ import annotations

import json
import re
import tempfile
from collections.abc import Callable
from datetime import UTC, datetime, timedelta
from pathlib import Path

from prefect import flow, get_run_logger

NUMERIC = ["age", "sib_sp", "parch", "fare"]
CATEGORICAL = ["pclass", "sex", "embarked"]
FEATURES = NUMERIC + CATEGORICAL
WINDOW_HOURS = 24
MIN_ROWS = 50
EXPERIMENT = "titanic-monitoring"

DRIFT_DDL = """
CREATE TABLE IF NOT EXISTS serving.drift (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_at timestamptz NOT NULL DEFAULT now(),
    window_start timestamptz NOT NULL,
    window_end timestamptz NOT NULL,
    rows_current integer NOT NULL,
    rows_reference integer NOT NULL,
    status text NOT NULL,
    drifted_columns integer,
    drift_share real,
    dataset_drift boolean,
    columns jsonb,
    mlflow_run_id text
)
"""
_COUNT = re.compile(r"DriftedColumnsCount\(drift_share=(?P<share>[0-9.]+)\)")
_VALUE = re.compile(
    r"ValueDrift\(column=(?P<column>[^,]+),method=(?P<method>[^,]+),threshold=(?P<threshold>[0-9.e-]+)\)"
)


def _typed(frame):
    """Same dtypes on both sides: numbers as float, categories as text."""
    import pandas as pd

    out = frame[FEATURES].copy()
    out[NUMERIC] = out[NUMERIC].astype(float)
    for column in CATEGORICAL:
        out[column] = out[column].map(lambda v: None if pd.isna(v) else str(v))
    return out


def reference(conn):
    """titanic.original, cleaned as for training."""
    import pandas as pd

    import titanic_eda as eda

    cur = conn.execute("SELECT * FROM titanic.original ORDER BY passenger_id")
    raw = pd.DataFrame(cur.fetchall(), columns=[c.name for c in cur.description])
    clean, _ = eda.clean(raw)
    return _typed(clean)


def current(conn, start: datetime, end: datetime):
    import pandas as pd

    cur = conn.execute(
        f"SELECT {', '.join(FEATURES)} FROM serving.predictions"
        " WHERE created_at >= %s AND created_at < %s",
        (start, end),
    )
    return _typed(pd.DataFrame(cur.fetchall(), columns=FEATURES))


def compare(ref, cur, report_path: Path) -> dict:
    """Evidently data drift of `cur` against `ref`; writes the HTML report to `report_path`."""
    from evidently import DataDefinition, Dataset, Report
    from evidently.presets import DataDriftPreset

    definition = DataDefinition(
        numerical_columns=NUMERIC, categorical_columns=CATEGORICAL
    )
    snapshot = Report([DataDriftPreset()]).run(
        Dataset.from_pandas(cur, data_definition=definition),
        Dataset.from_pandas(ref, data_definition=definition),
    )
    snapshot.save_html(str(report_path))
    summary: dict = {"columns": {}}
    for metric in snapshot.dict()["metrics"]:
        name, value = metric["metric_name"], metric["value"]
        if m := _COUNT.fullmatch(name):
            summary["drifted_columns"] = int(value["count"])
            summary["drift_share"] = float(value["share"])
            summary["dataset_drift"] = bool(value["share"] >= float(m["share"]))
        elif m := _VALUE.fullmatch(name):
            threshold, score = float(m["threshold"]), float(value)
            # p-value tests drift below the threshold; distance metrics drift above it.
            drifted = (
                score < threshold if "p_value" in m["method"] else score > threshold
            )
            summary["columns"][m["column"]] = {
                "method": m["method"], "score": score, "threshold": threshold, "drifted": drifted,
            }  # fmt: skip
    if "dataset_drift" not in summary or set(summary["columns"]) != set(FEATURES):
        raise RuntimeError(f"unexpected Evidently result: {sorted(summary['columns'])}")
    return summary


def log_to_mlflow(report_path: Path, summary: dict) -> str:
    """Log the report and its numbers as a run of EXPERIMENT; returns the run id."""
    import mlflow

    mlflow.set_experiment(EXPERIMENT)
    with mlflow.start_run(run_name="titanic-drift") as run:
        mlflow.log_params(
            {"window_hours": WINDOW_HOURS, "rows_current": summary["rows_current"]}
        )
        mlflow.log_metrics({
            "drift_share": summary["drift_share"],
            "drifted_columns": summary["drifted_columns"],
            "dataset_drift": float(summary["dataset_drift"]),
        })  # fmt: skip
        mlflow.log_artifact(str(report_path), artifact_path=None)
    return run.info.run_id


def check(
    conn,
    now: datetime | None = None,
    window_hours: int = WINDOW_HOURS,
    min_rows: int = MIN_ROWS,
    log_report: Callable[[Path, dict], str | None] = log_to_mlflow,
) -> dict:
    """Compare the window ending now with the training data and record the result."""
    end = now or datetime.now(UTC)
    start = end - timedelta(hours=window_hours)
    conn.execute(DRIFT_DDL)
    ref, cur = reference(conn), current(conn, start, end)
    result: dict = {"rows_current": len(cur), "rows_reference": len(ref), "status": "skipped",
                    "drifted_columns": None, "drift_share": None, "dataset_drift": None,
                    "columns": None, "mlflow_run_id": None}  # fmt: skip
    if len(cur) >= min_rows:
        with tempfile.TemporaryDirectory() as tmp:
            report = Path(tmp) / "drift-report.html"
            summary = compare(ref, cur, report)
            result.update(summary, status="ok")
            result["mlflow_run_id"] = log_report(report, result)
    conn.execute(
        "INSERT INTO serving.drift (window_start, window_end, rows_current, rows_reference, status,"
        " drifted_columns, drift_share, dataset_drift, columns, mlflow_run_id)"
        " VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)",
        (start, end, result["rows_current"], result["rows_reference"], result["status"],
         result["drifted_columns"], result["drift_share"], result["dataset_drift"],
         None if result["columns"] is None else json.dumps(result["columns"]), result["mlflow_run_id"]),
    )  # fmt: skip
    return result


@flow(name="titanic-drift")
def drift_titanic(window_hours: int = WINDOW_HOURS) -> dict:
    """Drift of the last `window_hours` of inference inputs against the training data."""
    import datasets_db
    import train

    log = get_run_logger()
    train.mlflow_login()
    with datasets_db.connect() as conn:
        conn.autocommit = True
        result = check(conn, window_hours=window_hours)
    log.info(
        "titanic-drift: %s, %d rows in %dh, drifted columns %s, dataset drift %s",
        result["status"], result["rows_current"], window_hours,
        result["drifted_columns"], result["dataset_drift"],
    )  # fmt: skip
    return result
