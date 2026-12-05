"""REQ-028 / T-075 — Spec: specs/requirements.md#REQ-028 (criterion 1) for synthetic.py.

Real SDV fits on a small cleaned frame: they pin the SDV API the generator uses (sdv==2.2.0).
"""

import numpy as np
import pandas as pd
import pytest

import synthetic

pytest.importorskip("sdv")


def cleaned(rows: int = 120, seed: int = 0) -> pd.DataFrame:
    rng = np.random.default_rng(seed)
    sex = rng.choice(["male", "female"], rows)
    return pd.DataFrame({
        "passenger_id": range(1, rows + 1), "name": "X", "ticket": "T", "cabin": None,
        "survived": (sex == "female").astype(int), "pclass": rng.choice([1, 2, 3], rows),
        "sex": sex, "age": rng.normal(30, 12, rows).clip(1, 80),
        "sib_sp": rng.integers(0, 3, rows), "parch": rng.integers(0, 2, rows),
        "fare": rng.gamma(2, 15, rows) + 1, "embarked": rng.choice(["S", "C", "Q"], rows),
    })  # fmt: skip


def test_default_is_tvae():
    """The report (docs/experiments/2026-12-05-synthesizers.md) recommends TVAE."""
    assert synthetic.DEFAULT == "tvae"


@pytest.mark.parametrize("name", synthetic.SYNTHESIZERS)
def test_rows_have_the_model_columns_types_and_ranges(name):
    rows, quality = synthetic.generate(cleaned(), 60, seed=1, name=name)
    assert list(rows.columns) == synthetic.COLUMNS
    assert len(rows) == 60 and 0.0 <= quality <= 1.0
    assert set(rows["survived"]) <= {0, 1} and set(rows["pclass"]) <= {1, 2, 3}
    assert set(rows["sex"]) <= {"male", "female"}
    assert set(rows["embarked"].dropna()) <= {"S", "C", "Q"}
    assert (rows["sib_sp"] % 1 == 0).all() and (rows["parch"] % 1 == 0).all()
    assert (rows[["age", "fare", "sib_sp", "parch"]].min() >= 0).all()


def test_seed_controls_output():
    a, _ = synthetic.generate(cleaned(), 30, seed=1)
    b, _ = synthetic.generate(cleaned(), 30, seed=1)
    c, _ = synthetic.generate(cleaned(), 30, seed=2)
    pd.testing.assert_frame_equal(a, b)
    assert not a.equals(c)


def test_ignores_identifiers_and_text():
    """Name, ticket and cabin are not modelled (the loader fills placeholders)."""
    rows, _ = synthetic.generate(cleaned(), 10, seed=1)
    assert not {"passenger_id", "name", "ticket", "cabin"} & set(rows.columns)
