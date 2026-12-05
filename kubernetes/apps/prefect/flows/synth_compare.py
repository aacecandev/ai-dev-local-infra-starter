"""REQ-028 / T-075 — compare synthesizers for the Titanic data (run by hand, see the report).

Spec: specs/requirements.md#REQ-028. Fits each candidate on the cleaned training part of the
pinned Titanic CSV (only the model's features and `survived`, explicit metadata), samples as
many rows, and scores it two ways:
- SDV quality score (column shapes and pair trends against the real training rows);
- TSTR: train the production pipeline on the synthetic rows only, ROC AUC on the real test rows
  (the fixed 20 % the training flow evaluates on).
Also trains on real + synthetic (what titanic-train does) to see whether the rows help.

    uv run python synth_compare.py [--seeds 3]   (from kubernetes/apps/prefect/flows)
"""

from __future__ import annotations

import argparse
import io
import json
import sys
import time
import urllib.request
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "titanic-code"))

import synthetic as syn
import titanic_eda as eda
import titanic_model as tm
from datasets_db import COLUMNS
from titanic import SOURCE_URL


def raw_frame() -> pd.DataFrame:
    """The pinned CSV with database column names."""
    return pd.read_csv(
        io.BytesIO(urllib.request.urlopen(SOURCE_URL, timeout=60).read())
    ).rename(columns=COLUMNS)


def legacy(raw_train: pd.DataFrame, num_rows: int, seed: int):
    """The generator before REQ-028: GaussianCopula on every raw column, types detected."""
    from titanic import gaussian_copula

    rows, quality = gaussian_copula(
        raw_train.rename(columns={v: k for k, v in COLUMNS.items()}), num_rows, seed
    )
    clean, _ = eda.clean(rows.rename(columns=COLUMNS))
    return clean, quality


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--seeds", type=int, default=3)
    args = parser.parse_args()
    raw = raw_frame()
    real, _ = eda.clean(raw)
    train, test = tm.split(real)
    raw_train = raw[raw["passenger_id"].isin(train["passenger_id"])]
    baseline = tm.evaluate(
        tm.build_pipeline().fit(train[tm.FEATURES], train[tm.TARGET]), test
    )
    print(
        json.dumps(
            {
                "synthesizer": "real only (baseline)",
                "roc_auc": round(baseline["roc_auc"], 4),
            }
        )
    )
    results = []
    for name in ("legacy_raw_copula", *syn.SYNTHESIZERS):
        for seed in range(args.seeds):
            start = time.monotonic()
            if name == "legacy_raw_copula":
                rows, quality = legacy(raw_train, len(train), seed)
            else:
                rows, quality = syn.generate(train, len(train), seed, name)
            tstr = tm.evaluate(
                tm.build_pipeline().fit(rows[tm.FEATURES], rows[tm.TARGET]), test
            )
            joined = pd.concat([train, rows], ignore_index=True)
            mixed = tm.evaluate(
                tm.build_pipeline().fit(joined[tm.FEATURES], joined[tm.TARGET]), test
            )
            result = {
                "synthesizer": name, "seed": seed, "quality": round(quality, 4),
                "tstr_roc_auc": round(tstr["roc_auc"], 4),
                "real_plus_synthetic_roc_auc": round(mixed["roc_auc"], 4),
                "seconds": round(time.monotonic() - start, 1),
            }  # fmt: skip
            results.append(result)
            print(json.dumps(result), flush=True)
    summary = (
        pd.DataFrame(results).groupby("synthesizer").mean(numeric_only=True).round(4)
    )
    print(summary.drop(columns="seed").to_string())


if __name__ == "__main__":
    main()
