"""REQ-021 — titanic-train: retrain the Titanic model and promote it in MLflow.

Spec: specs/requirements.md#REQ-021. Uses the notebook's own modules, unchanged
(`titanic_eda`, `titanic_model`, mounted from the shared ConfigMap titanic-code): reads
`titanic.original` from datasets-db, cleans it, trains on a fixed stratified split, logs and
registers a new version of `titanic-survival` as the MLflow user `prefect`, and moves the alias
`champion` to it when it beats the current champion on the same held-out rows.
"""

from __future__ import annotations

import os

from prefect import flow, get_run_logger, runtime

CHAMPION = "champion"
EXPERIMENT = "titanic-training"
METRIC = "roc_auc"


def read_original():
    """titanic.original from datasets-db (owner credentials from OpenBao, as titanic-load-db)."""
    import pandas as pd

    import datasets_db

    with datasets_db.connect() as conn, conn.cursor() as cur:
        cur.execute("SELECT * FROM titanic.original ORDER BY passenger_id")
        return pd.DataFrame(cur.fetchall(), columns=[c.name for c in cur.description])


def mlflow_login() -> None:
    """Set the MLflow user prefect for this process only; the password comes from OpenBao."""
    import hvac

    vault = hvac.Client(url=os.environ["VAULT_ADDR"])
    with open(os.environ["VAULT_K8S_TOKEN_PATH"], encoding="utf-8") as token:
        vault.auth.kubernetes.login(role=os.environ["VAULT_ROLE"], jwt=token.read())
    user = vault.secrets.kv.v2.read_secret_version(
        path=os.environ["MLFLOW_CREDENTIALS_PATH"],
        mount_point="secret",
        raise_on_deleted_version=True,
    )["data"]["data"]
    os.environ["MLFLOW_TRACKING_USERNAME"] = user["username"]
    os.environ["MLFLOW_TRACKING_PASSWORD"] = user["password"]


def champion_score(client, test, model_name: str) -> float | None:
    """The current champion's METRIC on `test`, or None when there is no champion yet."""
    import mlflow
    from mlflow.exceptions import MlflowException

    import titanic_model as tm

    try:
        client.get_model_version_by_alias(model_name, CHAMPION)
    except MlflowException:
        return None
    champion = mlflow.sklearn.load_model(f"models:/{model_name}@{CHAMPION}")
    return tm.evaluate(champion, test)[METRIC]


def train_and_promote(raw, trigger: str = "manual", run_id: str | None = None) -> dict:
    """Clean, train, register and promote; returns what happened (for logs and tests)."""
    import mlflow

    import titanic_eda as eda
    import titanic_model as tm

    real, report = eda.clean(raw)
    train, test = tm.split(real)
    model, metrics = tm.train(train, test)

    mlflow.set_experiment(EXPERIMENT)
    client = mlflow.MlflowClient()
    previous = champion_score(client, test, tm.REGISTERED_MODEL)
    logged = tm.log_to_mlflow(
        model,
        metrics,
        train,
        params={
            "data": "titanic.original",
            "cleaning": "titanic_eda.clean",
            "rows_in": report["rows_in"],
            "rows_out": report["rows_out"],
            "trigger": trigger,
            **({"prefect_flow_run": run_id} if run_id else {}),
        },
        run_name=f"titanic-train-{trigger}",
    )
    promoted = previous is None or metrics[METRIC] > previous
    if promoted:
        client.set_registered_model_alias(
            tm.REGISTERED_MODEL, CHAMPION, logged["version"]
        )
    return {
        "version": logged["version"],
        "run_id": logged["run_id"],
        "metrics": metrics,
        "champion_before": previous,
        "promoted": promoted,
    }


@flow(name="titanic-train")
def train_titanic(trigger: str = "manual") -> dict:
    """Retrain on titanic.original and promote the new version when it beats the champion."""
    log = get_run_logger()
    mlflow_login()
    result = train_and_promote(read_original(), trigger, str(runtime.flow_run.id))
    before = result["champion_before"]
    log.info(
        "titanic-survival v%s: %s %.3f (champion before: %s) -> %s",
        result["version"],
        METRIC,
        result["metrics"][METRIC],
        "none" if before is None else f"{before:.3f}",
        f"promoted to @{CHAMPION}" if result["promoted"] else f"@{CHAMPION} unchanged",
    )
    return result
