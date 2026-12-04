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


def test_req_013_save_and_load_round_trip(tmp_path):
    train, test = tm.split(frame())
    model, _ = tm.train(train, test)
    path = tm.save(model, tmp_path / "models" / "titanic.joblib")
    again = tm.load(path)
    assert (again.predict(test[tm.FEATURES]) == model.predict(test[tm.FEATURES])).all()


def test_req_013_module_has_no_notebook_or_cluster_dependency():
    tree = ast.parse(Path(tm.__file__).read_text(encoding="utf-8"))
    imported = {
        (node.module or "").split(".")[0] if isinstance(node, ast.ImportFrom) else alias.name.split(".")[0]
        for node in ast.walk(tree) if isinstance(node, (ast.Import, ast.ImportFrom))
        for alias in node.names
    }  # fmt: skip
    assert imported <= {"__future__", "pathlib", "pandas", "sklearn", "joblib"}, (
        imported
    )


@pytest.mark.parametrize("missing", ["survived", "sex"])
def test_req_013_missing_column_fails_loudly(missing):
    data = frame().drop(columns=missing)
    with pytest.raises(KeyError):
        tm.train(data, data)
