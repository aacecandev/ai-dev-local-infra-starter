"""REQ-013 — Titanic survival model: features, pipeline, training and evaluation.

Spec: specs/requirements.md#REQ-013, #REQ-014. Pure scikit-learn and pandas (DataFrame in,
fitted model and metrics out), with no notebook, database or cluster dependency, so the training
flow of the MLOps step 3 can import this module unchanged. `log_to_mlflow()` records a trained
model in whatever MLflow tracking server the caller configured (MLFLOW_TRACKING_URI and
credentials). Columns are the `datasets-db` names
(`titanic.original` / `titanic.synthetic`).
"""

from __future__ import annotations

import pandas as pd
from sklearn.compose import ColumnTransformer
from sklearn.ensemble import RandomForestClassifier
from sklearn.impute import SimpleImputer
from sklearn.metrics import accuracy_score, f1_score, roc_auc_score
from sklearn.model_selection import train_test_split
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import OneHotEncoder

TARGET = "survived"
NUMERIC = ["age", "sib_sp", "parch", "fare"]
CATEGORICAL = ["pclass", "sex", "embarked"]
FEATURES = NUMERIC + CATEGORICAL
RANDOM_STATE = 42
REGISTERED_MODEL = "titanic-survival"
# MLflow stores scikit-learn models with skops (no pickle) and loads only types declared trusted.
# These are the extra types of this pipeline's random forest, which we train ourselves.
SKOPS_TRUSTED_TYPES = ["numpy.dtype", "sklearn.tree._tree.Tree"]


def split(
    frame: pd.DataFrame, test_size: float = 0.2, random_state: int = RANDOM_STATE
):
    """Stratified train/test split of a frame with FEATURES and TARGET."""
    return train_test_split(
        frame, test_size=test_size, random_state=random_state, stratify=frame[TARGET]
    )


def split_joined(
    frame: pd.DataFrame, test_size: float = 0.2, random_state: int = RANDOM_STATE
):
    """REQ-028: test on real passengers only; train on everything else.

    The test set is the same stratified split of the original rows that `split` gives, so it does
    not move when synthetic rows are added. Training gets the remaining original rows plus every
    synthetic row. `frame` has a `source` column (`original` or a synthetic batch).
    """
    real = frame[frame["source"] == "original"]
    train_real, test = split(real, test_size=test_size, random_state=random_state)
    train = pd.concat([train_real, frame[frame["source"] != "original"]])
    return train, test


def build_pipeline(random_state: int = RANDOM_STATE) -> Pipeline:
    """Imputation + one-hot encoding + random forest; handles the NULLs of age and embarked."""
    preprocess = ColumnTransformer(
        [
            ("numeric", SimpleImputer(strategy="median"), NUMERIC),
            (
                "categorical",
                Pipeline(
                    [
                        ("impute", SimpleImputer(strategy="most_frequent")),
                        ("onehot", OneHotEncoder(handle_unknown="ignore")),
                    ]
                ),
                CATEGORICAL,
            ),
        ]
    )
    model = RandomForestClassifier(
        n_estimators=300, max_depth=6, min_samples_leaf=2, random_state=random_state
    )
    return Pipeline([("preprocess", preprocess), ("model", model)])


def evaluate(model: Pipeline, test: pd.DataFrame) -> dict[str, float]:
    """Accuracy, F1 and ROC AUC of `model` on `test`."""
    predicted = model.predict(test[FEATURES])
    probability = model.predict_proba(test[FEATURES])[:, 1]
    return {
        "accuracy": float(accuracy_score(test[TARGET], predicted)),
        "f1": float(f1_score(test[TARGET], predicted)),
        "roc_auc": float(roc_auc_score(test[TARGET], probability)),
    }


def train(
    train_frame: pd.DataFrame,
    test_frame: pd.DataFrame,
    random_state: int = RANDOM_STATE,
) -> tuple[Pipeline, dict[str, float]]:
    """Fit the pipeline on `train_frame`; return it with its metrics on `test_frame`.

    Train on synthetic rows and test on real ones (TSTR) to measure how useful the synthetic
    data is.
    """
    model = build_pipeline(random_state).fit(train_frame[FEATURES], train_frame[TARGET])
    return model, evaluate(model, test_frame)


def log_to_mlflow(
    model: Pipeline,
    metrics: dict[str, float],
    train_frame: pd.DataFrame,
    params: dict | None = None,
    registered_model_name: str = REGISTERED_MODEL,
    run_name: str | None = None,
) -> dict:
    """Log params, metrics and the fitted pipeline in a new MLflow run and register the model.

    Uses the active experiment and tracking settings. Returns the run id and model version.
    """
    import mlflow
    from mlflow.models import infer_signature

    forest = model.named_steps["model"]
    logged_params = {
        "model": type(forest).__name__,
        "n_estimators": forest.n_estimators,
        "max_depth": forest.max_depth,
        "min_samples_leaf": forest.min_samples_leaf,
        "random_state": forest.random_state,
        "features": ",".join(FEATURES),
        "train_rows": len(train_frame),
        **(params or {}),
    }
    example = train_frame[FEATURES].head(5)
    with mlflow.start_run(run_name=run_name) as run:
        mlflow.log_params(logged_params)
        mlflow.log_metrics(metrics)
        info = mlflow.sklearn.log_model(
            model,
            name="model",
            signature=infer_signature(example, model.predict(example)),
            input_example=example,
            registered_model_name=registered_model_name,
            skops_trusted_types=SKOPS_TRUSTED_TYPES,
        )
    return {"run_id": run.info.run_id, "version": str(info.registered_model_version)}
