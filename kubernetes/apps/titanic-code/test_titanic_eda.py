"""REQ-013 — Spec: specs/requirements.md#REQ-013 (criterion 2, cleaning) for titanic_eda.py."""

import ast
from pathlib import Path

import numpy as np
import pandas as pd

import titanic_eda as eda


def raw() -> pd.DataFrame:
    """datasets-db shaped rows with the problems the real and synthetic data have."""
    return pd.DataFrame({
        "passenger_id": [1, 2, 3, 3, 4, 5, 6, 7, 8],
        "survived": [0, 1, 1, 1, 0, 2, 1, 0, None],
        "pclass": [3, 1, 3, 3, 1, 2, 4, 2, 3],
        "name": [" Braund, Mr. Owen ", "Cumings, Mrs. John", "Heikkinen, Miss. Laina",
                 "Heikkinen, Miss. Laina", "Futrelle, Mr. Jacques", "Moran, Mr. James",
                 "X, Mr. Y", "Kelly, Mrs. Z", "Q, Mr. Q"],
        "sex": ["male", " Female", "female", "female", "MALE", "male", "male", "female", "male"],
        "age": [22.0, 38.0, None, None, -3.0, 140.0, 30.0, 26.0, 40.0],
        "sib_sp": [1, 1, 0, 0, 1, 0, 0, 0, 0],
        "parch": [0, 0, 0, 0, 0, 0, 0, 0, 0],
        "ticket": ["A/5 21171", "PC 17599", "STON/O2", "STON/O2", "113803", "330877", "1", "2", "3"],
        "fare": [7.25, 71.28, 7.92, 7.92, 0.0, 8.46, 10.0, -5.0, 9.0],
        "cabin": ["", "C85", None, None, "C123", " ", None, None, None],
        "embarked": ["S", "c", None, None, "S", "Q", "S", "S", "S"],
    })  # fmt: skip


def test_req_013_clean_drops_duplicates_and_invalid_target_or_class():
    clean, report = eda.clean(raw())
    assert clean["passenger_id"].tolist() == [1, 2, 3, 4, 7]
    assert report["dropped"] == {
        "duplicate_passenger_id": 1,
        "invalid_survived": 2,
        "invalid_pclass": 1,
    }


def test_req_013_clean_normalizes_strings():
    clean, _ = eda.clean(raw())
    assert set(clean["sex"]) == {"male", "female"}
    assert set(clean["embarked"]) <= {"S", "C", "Q"}
    assert clean.loc[clean["passenger_id"] == 1, "name"].item() == "Braund, Mr. Owen"
    assert clean.loc[clean["passenger_id"] == 1, "cabin"].isna().item()  # "" -> missing


def test_req_013_clean_treats_impossible_values_as_missing_then_imputes():
    clean, report = eda.clean(raw())
    by_id = clean.set_index("passenger_id")
    assert report["invalid_to_missing"] == {
        "age": 1,
        "fare": 2,
    }  # age -3; fare 0 and -5
    assert by_id["age"].between(0, 100).all()
    assert (by_id["fare"] > 0).all()
    assert clean[["age", "fare", "embarked"]].notna().all().all()
    assert report["imputed"] == {"age": 2, "fare": 2, "embarked": 1}


def test_req_013_age_imputed_with_median_of_same_sex_and_class():
    data = pd.DataFrame({
        "passenger_id": range(1, 6), "survived": [0, 1, 1, 0, 1], "pclass": [3, 3, 3, 1, 3],
        "name": "n", "sex": ["female", "female", "female", "female", "male"],
        "age": [20.0, 30.0, None, 60.0, 50.0], "sib_sp": 0, "parch": 0, "ticket": "t",
        "fare": 10.0, "cabin": None, "embarked": "S",
    })  # fmt: skip
    clean, _ = eda.clean(data)
    assert (
        clean.loc[clean["passenger_id"] == 3, "age"].item() == 25.0
    )  # female, 3rd class


def test_req_013_clean_casts_types_and_keeps_cabin_missing():
    clean, _ = eda.clean(raw())
    assert clean["survived"].dtype == np.int64
    assert clean["pclass"].dtype == np.int64
    assert (
        clean["cabin"].isna().sum() == 3
    )  # cabin is not imputed: missing means "no cabin"


def test_req_013_clean_does_not_modify_its_input():
    data = raw()
    before = data.copy()
    eda.clean(data)
    pd.testing.assert_frame_equal(data, before)


def test_req_013_clean_keeps_extra_columns_of_synthetic_rows():
    data = raw().assign(source_key="titanic/synthetic/a.csv", seed=1)
    clean, _ = eda.clean(data)
    assert {"source_key", "seed"} <= set(clean.columns)


def test_req_013_missing_values_table():
    table = eda.missing_values(raw())
    assert table.loc["cabin", "missing"] == 5  # None only; "" is fixed by clean()
    assert list(table.columns) == ["missing", "missing %"]
    assert "passenger_id" not in table.index  # only columns with missing values


def test_req_013_eda_module_has_no_notebook_or_cluster_dependency():
    tree = ast.parse(Path(eda.__file__).read_text(encoding="utf-8"))
    imported = {
        (node.module or "").split(".")[0] if isinstance(node, ast.ImportFrom) else alias.name.split(".")[0]
        for node in ast.walk(tree) if isinstance(node, (ast.Import, ast.ImportFrom))
        for alias in node.names
    }  # fmt: skip
    assert imported <= {"__future__", "pandas", "numpy"}, imported


def test_req_028_clean_joined_cleans_each_source_apart():
    """Synthetic batches reuse passenger ids 1..n: cleaned per source, nothing collides."""
    real = raw().assign(source="original")
    batch = raw().assign(source="titanic/synthetic/a.csv")
    clean, report = eda.clean_joined(pd.concat([real, batch], ignore_index=True))
    alone, _ = eda.clean(raw())
    assert (clean["source"] == "original").sum() == len(alone)
    assert (clean["source"] == "titanic/synthetic/a.csv").sum() == len(alone)
    assert set(report) == {"original", "titanic/synthetic/a.csv"}
    assert report["original"]["rows_in"] == len(raw())
