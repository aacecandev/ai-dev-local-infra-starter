# Datasets database and Titanic notebook (REQ-012, REQ-013)

Branch `feature/REQ-012-datasets-db`; delivery `ask-on-risk`; runner `./scripts/run.sh test` (spec tests `tests/specs/*.sh`, flow tests with `uv run --frozen` in `kubernetes/apps/prefect/flows`).

## Specs

- **S1** (step 1) "Postgres `datasets-db` + flow `titanic-load-db`": tables `titanic.original` and `titanic.synthetic` (with `seed`, `run_id`). One source for the rest ("tambien otras aplicaciones, pero no se cuales").
- **S2** The load is idempotent: `titanic.original` is replaced in one transaction; each synthetic file is loaded once (keyed by its S3 key). It runs by hand and after `titanic-ingest` and `titanic-synthetic`, so the database follows the bucket.
- **S3** Assumption (pattern of REQ-010/011): credentials generated in OpenBao by tofu; the Prefect worker writes as the database owner; JupyterLab (and later apps) read as a read-only role; both read their credentials with hvac (OpenBao policies `prefect` and `jupyter` extended), never from the pod environment.
- **S4** (between step 1 and step 2) "un jupyter notebook, un fichero, que se tiene que cargar al levantar el entorno. Este notebook hara EDA, dataviz y entrenara el modelo. primero lo deja en local, y cuando tengamos mlflow, lo dejara alli."
- **S5** "Ese codigo de entrenamiento sera el que hay que promote al paso 3": training lives in an importable module next to the notebook, so the step 3 flow reuses it unchanged.
- **S6** Assumption: the notebook is copied into the Jupyter home on pod start only if absent (a new environment always gets it; user edits survive restarts). The model is saved under the Jupyter home ("en local").

## Tasks

| ID | Specs | Task | Route | Status | Commit |
| --- | --- | --- | --- | --- | --- |
| T-039 | S1, S3 | CNPG `datasets-db` (namespace `datasets`), tofu credentials, read-only role, OpenBao policy paths, spec test, docs | inline | done | 61db4ad |
| T-040 | S1, S2 | Flow `titanic-load-db` (+ seed/run metadata on synthetic objects), chained after ingest and synthetic; tests against a real Postgres | inline | done | see L3 |
| T-041 | S4, S5, S6 | Notebook `titanic.ipynb` + module `titanic_model.py`, loaded on Jupyter start; reads `datasets-db`; saves the model locally | inline | pending | |
| T-042 | S1-S6 | Live check on a new cluster | inline | pending | |

## Log

- **L1** (2026-12-04) "sí, empieza con el paso 1, hazlo con odd / pero entre el paso 1 y el paso 2 quiero añadir un jupyter notebook, un fichero, que se tiene que cargar al levantar el entorno. Este notebook hara EDA, dataviz y entrenara el modelo. primero lo deja en local, y cuando tengamos mlflow, lo dejara alli. Ese codigo de entrenamiento sera el que hay que promote al paso 3"
- **L2** Context: step 1 of the proposed MLOps path (Postgres → MLflow → train flow → inference API → monitoring); consumers beyond Jupyter are not known yet, so a shared Postgres over DuckDB.
- **L3** T-039/T-040: spec test RED 12 FAIL; GREEN 25 ok. Flow tests 19 passed, 6 of them against a throwaway postgres:17 with the same bootstrap SQL (reader cannot INSERT/DELETE/CREATE). The loader tests were written with the module, so their RED was not observed separately. `req-009-openbao.sh` updated: policy `jupyter` may now read `platform/datasets-db/reader` (requested by REQ-012). Suite 453 ok.
