"""REQ-025 / T-067 — Spec: specs/requirements.md#REQ-025

The tests train with the real training code (kubernetes/apps/titanic-code/titanic_model.py) and
register versions in a real MLflow (SQLite store in a temporary directory), as the training
flow does, then call the API through FastAPI's test client.
"""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "kubernetes" / "apps" / "titanic-code"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest


@pytest.fixture
def tracking(tmp_path, monkeypatch):
    """A real MLflow registry (SQLite) in a temporary directory, as the tracking server."""
    import mlflow

    monkeypatch.setenv("MLFLOW_TRACKING_URI", f"sqlite:///{tmp_path}/mlflow.db")
    monkeypatch.delenv(
        "PGHOST", raising=False
    )  # no prediction log unless a test sets one
    monkeypatch.chdir(tmp_path)  # artifacts under ./mlruns
    mlflow.set_tracking_uri(f"sqlite:///{tmp_path}/mlflow.db")
    mlflow.set_experiment("serving-tests")
    yield mlflow.MlflowClient()
