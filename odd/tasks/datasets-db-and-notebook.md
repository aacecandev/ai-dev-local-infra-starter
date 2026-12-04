# Datasets database and Titanic notebook (REQ-012, REQ-013)

Branch `feature/REQ-012-datasets-db`; delivery `ask-on-risk`; runner `./scripts/run.sh test` (spec tests `tests/specs/*.sh`, flow tests with `uv run --frozen` in `kubernetes/apps/prefect/flows`).

## Specs

- **S1** (step 1) "Postgres `datasets-db` + flow `titanic-load-db`": tables `titanic.original` and `titanic.synthetic` (with `seed`, `run_id`). One source for the rest ("other applications too, but I don't know which ones").
- **S2** The load is idempotent: `titanic.original` is replaced in one transaction; each synthetic file is loaded once (keyed by its S3 key). It runs by hand and after `titanic-ingest` and `titanic-synthetic`, so the database follows the bucket.
- **S3** Credentials generated in OpenBao by tofu; the Prefect worker writes `titanic` as the database owner; JupyterLab "must have read access to the raw data, and write access to a different table (or is it a schema?) where it can do, for example, feature engineering for a feature store": role `jupyter` reads `titanic` and owns schema `features`; role `reader` (assumption: kept for the unknown other apps) reads both. All read with hvac, never from the pod environment. (rewritten 2026-12-04, L5)
- **S8** (translated) "The notebook is missing the dataset cleaning. And you have to put the notebook code (the cleaning code) in a file titanic_eda.py": `titanic_eda.clean()` with the cleaning rules; the notebook calls it on real and synthetic rows.
- **S7** "Jupyter must no longer have S3 access, only Prefect, to load the data": no RustFS user, S3 keys or S3 settings for JupyterLab.
- **S4** (between step 1 and step 2) "a Jupyter notebook, one file, that must be loaded when the environment comes up. This notebook will do EDA and data visualization and train the model. First it keeps the model locally, and once we have MLflow, it will store it there."
- **S5** "That training code is what must be promoted to step 3": training lives in an importable module next to the notebook, so the step 3 flow reuses it unchanged.
- **S6** Assumption: the notebook is copied into the Jupyter home on pod start only if absent (a new environment always gets it; user edits survive restarts). The model is saved under the Jupyter home ("en local").

## Tasks

| ID | Specs | Task | Route | Status | Commit |
| --- | --- | --- | --- | --- | --- |
| T-039 | S1, S3 | CNPG `datasets-db` (namespace `datasets`), tofu credentials, read-only role, OpenBao policy paths, spec test, docs | inline | done | 61db4ad |
| T-040 | S1, S2 | Flow `titanic-load-db` (+ seed/run metadata on synthetic objects), chained after ingest and synthetic; tests against a real Postgres | inline | done | see L3 |
| T-041 | S4, S5, S6 | Notebook `titanic.ipynb` + module `titanic_model.py`, loaded on Jupyter start; reads `datasets-db`; saves the model locally | inline | done | see L4 |
| T-043 | S3, S7 | Remove JupyterLab S3 access; role `jupyter` + schema `features`; notebook writes features | inline | done | see L7 |
| T-044 | S4, S5, S8 | Cleaning step in the notebook; its code in `titanic_eda.py` (seeded and tested like `titanic_model.py`) | inline | done | see L9 |
| T-042 | S1-S8 | Live check on a new cluster | inline | pending | |

## Log

- **L1** (2026-12-04) "yes, start with step 1, do it with ODD / but between step 1 and step 2 I want to add a Jupyter notebook, one file, that must be loaded when the environment comes up. This notebook will do EDA and data visualization and train the model. First it keeps the model locally, and once we have MLflow, it will store it there. That training code is what must be promoted to step 3"
- **L2** Context: step 1 of the proposed MLOps path (Postgres → MLflow → train flow → inference API → monitoring); consumers beyond Jupyter are not known yet, so a shared Postgres over DuckDB.
- **L3** T-039/T-040: spec test RED 12 FAIL; GREEN 25 ok. Flow tests 19 passed, 6 of them against a throwaway postgres:17 with the same bootstrap SQL (reader cannot INSERT/DELETE/CREATE). The loader tests were written with the module, so their RED was not observed separately. `req-009-openbao.sh` updated: policy `jupyter` may now read `platform/datasets-db/reader` (requested by REQ-012). Suite 453 ok.
- **L4** T-041: notebook (19 cells) + `titanic_model.py` (8 tests, sklearn 1.9.1/pandas 3.1.1 as in scipy-notebook:2026-11-29); spec test RED 4 FAIL without the wiring, GREEN 12 ok. Executed end to end with `jupyter nbconvert --execute` in the scipy-notebook image against a TLS Postgres with the datasets-db bootstrap and a stub OpenBao (real 891 rows + one SDV run seed 42): 3 figures, real→real accuracy 0.810 / ROC AUC 0.838, synthetic→real 0.771 / 0.814, model saved (1.6 MiB). Fixed a duplicate-index error in the real-vs-synthetic plot found by that run. `req-003-jupyter.sh` now expects 3 containers on the Jupyter image (seed-notebooks added). Suite 465 ok.
- **L5** (2026-12-04) User, during the T-041 review: "Jupyter must no longer have S3 access, only Prefect, to load the data / Jupyter must have read access to the raw data, and write access to a different table (or is it a schema?) where it can do, for example, feature engineering for a feature store". Answer: a schema (`features`), owned by role `jupyter`. Rewrites S3, adds S7 and T-043; changes REQ-004 (S3 access from T-019/T-034 removed).
- **L6** Native review of T-039..T-041 (lineage review-a3bf89d0c03d2fb2, risk + reliability): one CRITICAL, `cp -n` exits 1 on existing files with coreutils 9.2-9.4 (the scipy image has 9.7, exit 0). Corrected with an explicit `[ -e ] || cp` loop (re-run and edit-preservation checked in the scipy image and ubuntu:24.04); targeted validation approved; acknowledged.

- **L7** T-043: spec tests RED (req-004 3, req-003 2, req-009 2, req-012 10 FAIL) then GREEN; grant test against PostgreSQL (jupyter reads titanic, cannot INSERT/UPDATE/CREATE there, creates and writes features.passenger; reader reads features but cannot write; app cannot create in features). Notebook executed in the scipy image against a TLS Postgres bootstrapped with the SQL taken from the manifest, as `jupyter`: features.passenger 891 rows, 4 figures, same metrics; `jupyter` gets "permission denied" deleting titanic.original. All user quotes in odd/ and specs/ translated to English. Suite 466 ok.
- **L8** Native review of T-043 (lineage from base 7e173cbc): consent declined by the user; T-043 checked by its own tests only.
- **L9** (2026-12-04, translated) "The notebook is missing the dataset cleaning. And you have to put the notebook code (the cleaning code) in a file titanic_eda.py". T-044: `titanic_eda.py` (`clean()`, `missing_values()`), 9 tests RED (module missing) then GREEN; on the real data: 15 fares of 0 to missing, 177 ages, 15 fares and 2 ports imputed, no rows dropped. Notebook (25 cells) executed in the scipy image against the TLS Postgres as `jupyter`: cleaning report for real and synthetic, only `cabin` missing after cleaning, 4 figures, real→real accuracy 0.810 / ROC AUC 0.849, synthetic→real 0.754 / 0.812.

