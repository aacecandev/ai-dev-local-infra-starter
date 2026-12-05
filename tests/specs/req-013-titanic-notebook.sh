#!/usr/bin/env bash
# REQ-013 / T-041 — Spec: specs/requirements.md#REQ-013
# Titanic notebook + training module, seeded into the JupyterLab home on start.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

nb=kubernetes/apps/jupyter/notebooks
out="$(mise exec -- kubectl kustomize kubernetes/apps)"
dep="$(doc Deployment jupyter)"

# --- criterion 1: in the home after up, never overwritten -----------------------------------
seed="$(grep -A6 "name: seed-notebooks" -B12 <<<"$dep" | tr -s " \n" " ")"
# shellcheck disable=SC2016 # literal $f, as written in the manifest
if grep -qF 'for f in /notebooks/titanic.ipynb /titanic-code/titanic_eda.py /titanic-code/titanic_model.py; do [ -e /home/jovyan/titanic/$(basename $f) ] || cp $f /home/jovyan/titanic/; done' <<<"$seed"; then
  ok "init container copies only missing files"
else no "init container copies only missing files"; fi
hasnt "$seed" "cp -n" "no cp -n (its exit status differs between coreutils versions)"
has "$dep" "name: jupyter-notebooks-[a-z0-9]+$" "notebooks ConfigMap mounted (hash-suffixed)"
cm="$(awk 'BEGIN{RS="---"} /kind: ConfigMap/ && /name: jupyter-notebooks-/' <<<"$out")"
has "$cm" "titanic.ipynb:" "ConfigMap carries the notebook"
code="$(awk 'BEGIN{RS="---"} /kind: ConfigMap/ && /name: titanic-code\n/ && /namespace: jupyter/' <<<"$out")"
has "$code" "titanic_model.py:" "shared ConfigMap titanic-code carries the training module (REQ-021)"
has "$code" "titanic_eda.py:" "shared ConfigMap titanic-code carries the cleaning module (REQ-021)"
has "$dep" "name: titanic-code$" "JupyterLab mounts the shared code"

# --- criterion 2, 3: what the notebook does -------------------------------------------------
src="$(cat $nb/titanic.ipynb)"
has "$src" "DATASETS_DB_CREDENTIALS_PATH" "notebook reads its database credentials from OpenBao"
has "$src" "FROM titanic.original" "notebook reads the real data"
has "$src" "FROM titanic.synthetic" "notebook reads the synthetic data"
has "$src" "eda.clean\\(raw_real\\)" "notebook cleans the real data with titanic_eda"
has "$src" "eda.clean\\(raw_synthetic\\)" "notebook cleans the synthetic data the same way"
has "$src" "sns\\." "notebook plots with seaborn"
has "$src" "tm.train\\(" "notebook trains through titanic_model"
has "$src" "tm.log_to_mlflow\\(" "notebook stores the model in MLflow (REQ-014), not in the home"
hasnt "$src" "tm.save\\(|joblib" "no local model file"
if mise exec -- uv run -q --no-project --with nbformat python -c \
  "import nbformat,sys; nbformat.validate(nbformat.read(sys.argv[1], as_version=4))" $nb/titanic.ipynb; then
  ok "notebook is valid nbformat"
else no "notebook is valid nbformat"; fi

# --- criteria 2-4: cleaning and training modules, with the versions of the JupyterLab image ---------------
if log="$(cd kubernetes/apps/titanic-code && PYTHONDONTWRITEBYTECODE=1 mise exec -- uv run -q --no-project --python 3.13 \
  --with scikit-learn==1.9.1 --with pandas==3.1.1 --with mlflow-skinny==3.16.0 \
  --with skops==0.16.0 --with pytest \
  python -m pytest -q -rs -p no:cacheprovider 2>&1)" && ! grep -q "skipped" <<<"$log"; then
  ok "titanic_eda and titanic_model tests pass (none skipped: the MLflow tests need Docker)"
else
  no "titanic_eda and titanic_model tests pass (none skipped: the MLflow tests need Docker)"
  tail -20 <<<"$log"
fi
exit $fail
