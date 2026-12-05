# Training flow: Prefect retrains and promotes the Titanic model in MLflow (REQ-021)

Branch `feature/REQ-021-training-flow`; delivery `ask-on-risk`; runner `./scripts/run.sh test` (spec tests, `uv run` Python tests with Docker for PostgreSQL and MLflow).

## Specs

- **S1** Step 3 of the MLOps path (translated from the proposal the user accepted): "a Prefect flow that retrains with `titanic_eda.py` and `titanic_model.py` and registers the model in MLflow with its own user `prefect`". From REQ-013 (translated): "That training code is what must be promoted to step 3": the flow imports the same modules as the notebook, unchanged.
- **S2** The flow reads `titanic.original` from `datasets-db`, cleans it with `titanic_eda.clean()`, trains with `titanic_model.train()` on a fixed stratified split and logs and registers a new version of `titanic-survival` with `titanic_model.log_to_mlflow()`, as the MLflow user `prefect`.
- **S3** It runs by hand and at the end of `titanic-load-db` when the load brought new rows (accepted proposal: "manually, and automatically at the end of `titanic-load-db` when new data arrives").
- **S4** Promotion (accepted proposal): when the new version beats the current `champion` on the same held-out real rows (ROC AUC), or there is no champion, the flow sets the alias `champion` on it; the inference API (step 4) will load `models:/titanic-survival@champion`.
- **S5** Assumptions, following the existing patterns: MLflow user `prefect` created by the `mlflow-users` Job, credentials in OpenBao (`platform/mlflow/prefect`, policy `prefect`); the registered model `titanic-survival` is created by the admin and both `jupyter` and `prefect` get EDIT on it (otherwise only its creator could add versions); the worker reads the database with the owner credentials it already holds.

## Tasks

| ID | Specs | Task | Route | Status | Commit |
| --- | --- | --- | --- | --- | --- |
| T-057 | S1 | Move `titanic_eda.py` / `titanic_model.py` (and their tests) to `kubernetes/apps/titanic-code/`, one ConfigMap per namespace (jupyter, prefect); JupyterLab seeds them from there | inline | done | see L3 |
| T-058 | S5 | MLflow user `prefect`, registered model `titanic-survival` with EDIT for `jupyter` and `prefect` (users Job), OpenBao policy and worker settings | inline | done | see L4 |
| T-059 | S2, S3, S4 | Flow `titanic-train` (deployment, chained after a load with new rows), promotion to `champion`; tests against PostgreSQL and MLflow | inline | done | see L5 |
| T-060 | S1-S5 | Live check on a new cluster | inline | pending | |

## Log

- **L1** (2026-12-05, translated) "where do we continue?" → proposal for step 3 (MLflow user `prefect`, read access to the database, flow `titanic-train` reusing the notebook modules, manual and automatic trigger, promotion to `champion`) → "yes".
- **L2** Kustomize does not load files outside a kustomization directory, so the Prefect kustomization cannot read `kubernetes/apps/jupyter/notebooks/*.py`; the modules move to a shared kustomization that generates a ConfigMap per namespace.
- **L3** T-057: modules and their tests moved (git mv) to `kubernetes/apps/titanic-code/` (ConfigMap `titanic-code` in `jupyter` and `prefect`, fixed name). The first seed command used `${f##*/}`, which the apps layer's Flux postBuild substitution would have emptied; `req-003-jupyter.sh` caught it and the command now uses `$(basename $f)`. The rendered command, run twice in ubuntu:24.04, copies the three files once and keeps an edited file.
- **L4** T-058: MLflow 3.16 moved the auth permission API to `/api/3.0/mlflow/users/permissions/{get,grant,revoke}` (`resource_type=registered_model`); `grant` refuses an existing permission (RESOURCE_ALREADY_EXISTS), so `ensure_users.py` reads it first, keeps EDIT/MANAGE and replaces weaker ones. Against a real MLflow 3.16.0: model created, EDIT granted to `jupyter` and `prefect`; both create versions and set the `champion` alias, a user without the grant is rejected; second run "kept"; a permission lowered to READ is raised back ("updated"). 10 unit tests. Spec test `req-021-training-flow.sh` written for T-057..T-059: the T-059 checks stay red until the flow lands.
- **L5** T-059: `train.py` (`titanic-train`), chained from `titanic-load-db` when the original was loaded (synthetic-only loads do not retrain: training uses `titanic.original`). Worker deps add `mlflow-skinny==3.16.0` and `skops==0.16.0` (uv lock + export). Tests against a real MLflow 3.16.0 with basic auth, users and model created by `ensure_users.py`, training as `prefect`: first version becomes champion; a version from a trivial classifier is registered but does not take the alias; a better version takes it from a weaker champion; the champion loads and predicts; the load starts training only when the original changed. A first version of the "worse" test compared two noise-trained models and was flaky by design; replaced with a DummyClassifier. 25 flow tests; the shared modules' 18 tests also pass with the worker's Python 3.11 / pandas 2.3.3.
