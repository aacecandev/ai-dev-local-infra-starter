"""REQ-028 / T-075 — synthetic Titanic passengers from the cleaned features.

Spec: specs/requirements.md#REQ-028. The synthesizer learns only what the model uses: the seven
features and `survived`, after `titanic_eda.clean()`, with explicit metadata (categories as
categories, counts with no decimals, non-negative ranges). Identifiers and free text (name, ticket, cabin) are not
modelled: the loader fills them with placeholders. The candidates are compared in
synth_compare.py; DEFAULT is the one the report recommends.
"""

from __future__ import annotations

import pandas as pd

COLUMNS = ["survived", "pclass", "sex", "age", "sib_sp", "parch", "fare", "embarked"]
SYNTHESIZERS = ("gaussian_copula", "ctgan", "tvae")
# docs/experiments/2026-12-05-synthesizers.md: TVAE gives the most realistic and the most useful
# rows (quality 0.84, ROC AUC 0.82 trained on synthetic only, the steadiest across seeds).
DEFAULT = "tvae"
TABLE = "titanic"


def metadata():
    from sdv.metadata import Metadata

    return Metadata.load_from_dict({
        "tables": {TABLE: {"columns": {
            "survived": {"sdtype": "categorical"},
            "pclass": {"sdtype": "categorical"},
            "sex": {"sdtype": "categorical"},
            "embarked": {"sdtype": "categorical"},
            # SDV 2.x numerical options: range and decimal places (counts are whole numbers).
            "age": {"sdtype": "numerical", "range_min": 0, "range_max": 100},
            "fare": {"sdtype": "numerical", "range_min": 0},
            "sib_sp": {"sdtype": "numerical", "range_min": 0, "decimal_places": 0},
            "parch": {"sdtype": "numerical", "range_min": 0, "decimal_places": 0},
        }}},
    })  # fmt: skip


def _synthesizer(name: str, meta):
    from sdv.single_table import (
        CTGANSynthesizer,
        GaussianCopulaSynthesizer,
        TVAESynthesizer,
    )

    if name == "gaussian_copula":
        # Age and fare are skewed: a truncated normal (age) and gamma-like beta (fare) fit better
        # than the default.
        return GaussianCopulaSynthesizer(
            meta, numerical_distributions={"age": "truncnorm", "fare": "gamma"}
        )
    if name == "ctgan":
        return CTGANSynthesizer(meta, epochs=300)
    if name == "tvae":
        return TVAESynthesizer(meta, epochs=300)
    raise ValueError(f"unknown synthesizer {name!r}")


def generate(clean: pd.DataFrame, num_rows: int, seed: int, name: str = DEFAULT):
    """Fit `name` on the cleaned rows and sample `num_rows`; returns (rows, SDV quality score)."""
    import numpy as np
    import torch
    from sdv.evaluation import evaluate_quality

    real = clean[COLUMNS].reset_index(drop=True)
    real = real.astype({"pclass": str, "survived": str})
    meta = metadata()
    np.random.seed(seed)
    torch.manual_seed(seed)
    synthesizer = _synthesizer(name, meta)
    synthesizer.fit({TABLE: real})
    synthesizer._set_random_state(
        seed
    )  # pinned by test_req_011_gaussian_copula_seed_controls_output
    rows = synthesizer.sample(num_rows=num_rows)
    rows = rows[TABLE] if isinstance(rows, dict) else rows
    report = evaluate_quality({TABLE: real}, {TABLE: rows}, meta, verbose=False)
    rows = rows[COLUMNS].astype({"pclass": int, "survived": int})
    return rows, report.get_score()
