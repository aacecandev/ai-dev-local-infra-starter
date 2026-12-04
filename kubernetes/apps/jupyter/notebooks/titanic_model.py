"""REQ-013 — Titanic survival model: features, pipeline, training and evaluation.

Spec: specs/requirements.md#REQ-013. Pure scikit-learn and pandas (DataFrame in, fitted model
and metrics out), with no notebook, database or cluster dependency, so the training flow of the
MLOps step 3 can import this module unchanged. Columns are the `datasets-db` names
(`titanic.original` / `titanic.synthetic`).
"""

from __future__ import annotations

from pathlib import Path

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


def split(
    frame: pd.DataFrame, test_size: float = 0.2, random_state: int = RANDOM_STATE
):
    """Stratified train/test split of a frame with FEATURES and TARGET."""
    return train_test_split(
        frame, test_size=test_size, random_state=random_state, stratify=frame[TARGET]
    )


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


def save(model: Pipeline, path: str | Path) -> Path:
    """Persist the fitted pipeline with joblib (local file until MLflow exists)."""
    import joblib

    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    joblib.dump(model, path)
    return path


def load(path: str | Path) -> Pipeline:
    import joblib

    return joblib.load(path)
