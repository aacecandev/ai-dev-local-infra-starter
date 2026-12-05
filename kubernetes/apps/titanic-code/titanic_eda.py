"""REQ-013 — Titanic data cleaning and EDA helpers used by the Titanic notebook.

Spec: specs/requirements.md#REQ-013. Pure pandas (DataFrame in, DataFrame and report out), with
no notebook, database or cluster dependency, so the training flow of the MLOps step 3 can clean
the data exactly as the notebook does. Columns are the `datasets-db` names; extra columns (for
example `source_key` and `seed` of synthetic rows) are kept.

`clean()` applies, in order:

1. Strip text columns; empty strings become missing; `sex` lower case, `embarked` upper case.
2. Drop rows with a duplicate `passenger_id`, a `survived` outside {0, 1} or a `pclass` outside
   {1, 2, 3} (the target and the class cannot be guessed).
3. Impossible values become missing: `age` outside [0, 100], `fare` <= 0.
4. Impute: `age` with the median of the same sex and class (overall median as fallback), `fare`
   with the median of the class, `embarked` with the most frequent port. `cabin` is not imputed:
   missing means the passenger had no cabin recorded.
5. Cast `survived`, `pclass`, `sib_sp` and `parch` to integers.
"""

from __future__ import annotations

import pandas as pd

TEXT = ["name", "sex", "ticket", "cabin", "embarked"]


def missing_values(frame: pd.DataFrame) -> pd.DataFrame:
    """Columns with missing values: count and percentage, most missing first."""
    missing = frame.isna().sum()
    missing = missing[missing > 0].sort_values(ascending=False)
    return pd.DataFrame(
        {"missing": missing, "missing %": (missing / len(frame) * 100).round(1)}
    )


def clean(frame: pd.DataFrame) -> tuple[pd.DataFrame, dict]:
    """Cleaned copy of `frame` and a report of what changed (see the module docstring)."""
    data = frame.copy()
    report: dict = {
        "rows_in": len(data),
        "dropped": {},
        "invalid_to_missing": {},
        "imputed": {},
    }

    for column in TEXT:
        if column in data:
            data[column] = data[column].astype("string").str.strip().replace("", pd.NA)
    data["sex"] = data["sex"].str.lower()
    data["embarked"] = data["embarked"].str.upper()

    def drop(reason: str, bad: pd.Series) -> None:
        nonlocal data
        report["dropped"][reason] = int(bad.sum())
        data = data[~bad]

    drop("duplicate_passenger_id", data["passenger_id"].duplicated(keep="first"))
    drop("invalid_survived", ~data["survived"].isin([0, 1]))
    drop("invalid_pclass", ~data["pclass"].isin([1, 2, 3]))

    data["age"] = pd.to_numeric(data["age"], errors="coerce").astype(float)
    data["fare"] = pd.to_numeric(data["fare"], errors="coerce").astype(float)
    for column, bad in (
        ("age", ~data["age"].between(0, 100) & data["age"].notna()),
        ("fare", data["fare"] <= 0),
    ):
        report["invalid_to_missing"][column] = int(bad.sum())
        data.loc[bad, column] = float("nan")

    def impute(column: str, values: pd.Series) -> None:
        missing = data[column].isna()
        report["imputed"][column] = int(missing.sum())
        data.loc[missing, column] = values[missing]

    by_sex_class = data.groupby(["sex", "pclass"])["age"].transform("median")
    impute("age", by_sex_class.fillna(data["age"].median()))
    impute(
        "fare",
        data.groupby("pclass")["fare"]
        .transform("median")
        .fillna(data["fare"].median()),
    )
    impute("embarked", pd.Series(data["embarked"].mode().iloc[0], index=data.index))

    for column in ("survived", "pclass", "sib_sp", "parch"):
        data[column] = data[column].astype("int64")
    data = data.reset_index(drop=True)
    report["rows_out"] = len(data)
    return data, report


def clean_joined(frame: pd.DataFrame) -> tuple[pd.DataFrame, dict]:
    """REQ-028: clean `titanic.joined` one `source` at a time.

    Each synthetic batch numbers its passengers 1..n, like the original: cleaning the sources
    together would drop them as duplicate passenger ids. Returns the cleaned rows, `source`
    kept, and one cleaning report per source.
    """
    parts, reports = [], {}
    for source, rows in frame.groupby("source", sort=True):
        clean_rows, reports[source] = clean(rows.drop(columns="source"))
        parts.append(clean_rows.assign(source=source))
    return pd.concat(parts, ignore_index=True), reports
