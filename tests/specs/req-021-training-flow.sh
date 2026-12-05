#!/usr/bin/env bash
# REQ-021 / T-057..T-059 — Spec: specs/requirements.md#REQ-021
# Training flow: shared code, MLflow user prefect, titanic-train with promotion to champion.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"

# --- criterion 1: one copy of the code, in both namespaces ----------------------------------
for ns in jupyter prefect; do
  cm="$(awk -v ns="namespace: $ns" 'BEGIN{RS="---"} /kind: ConfigMap/ && /name: titanic-code\n/ && index($0, ns)' <<<"$out")"
  has "$cm" "titanic_eda.py:" "titanic-code in $ns carries titanic_eda.py"
  has "$cm" "titanic_model.py:" "titanic-code in $ns carries titanic_model.py"
done
if [[ ! -e kubernetes/apps/jupyter/notebooks/titanic_model.py ]]; then ok "no second copy in the notebook folder"; else
  no "no second copy in the notebook folder"; fi

# --- criterion 5: MLflow user prefect and the shared registered model -----------------------
has "$(cat kubernetes/apps/mlflow/tofu/main.tf)" 'name *= "platform/mlflow/prefect"' "tofu writes platform/mlflow/prefect"
has "$(doc ExternalSecret mlflow-prefect)" "key: platform/mlflow/prefect" "mlflow-prefect from OpenBao"
job="$(doc Job mlflow-users)"
has "$(grep -A1 'name: MLFLOW_USERS' <<<"$job")" "value: jupyter prefect( |$)" "users Job creates jupyter and prefect"
has "$(grep -A1 'name: MLFLOW_MODELS' <<<"$job")" "value: titanic-survival$" "users Job creates titanic-survival"
has "$(grep -A1 'name: MLFLOW_MODEL_EDITORS' <<<"$job")" "value: jupyter prefect$" "both clients can add versions"
pol="$(sed -n '/initialize "prefect"/,/^          }$/p' kubernetes/infra-platform/openbao/helmrelease.yaml)"
has "$pol" 'path "secret/data/platform/mlflow/prefect"' "policy prefect reads its MLflow user"
hasnt "$pol" 'platform/mlflow/(admin|jupyter|db|flask)' "policy prefect reads no other MLflow secret"
wrk="$(doc HelmRelease prefect-worker)"
has "$(grep -A1 'name: MLFLOW_CREDENTIALS_PATH' <<<"$wrk")" "value: platform/mlflow/prefect$" "worker knows where its MLflow user is"
has "$(grep -A1 'name: MLFLOW_TRACKING_URI' <<<"$wrk")" "value: http://mlflow.mlflow.svc$" "worker talks to MLflow in-cluster"
hasnt "$wrk" "MLFLOW_TRACKING_PASSWORD" "no MLflow password in the worker environment"

# --- criteria 2-4: the flow -----------------------------------------------------------------
flows=kubernetes/apps/prefect/flows
has "$wrk" "name: titanic-code$" "worker mounts the shared code"
has "$(cat $flows/train.py 2>/dev/null)" '@flow\(name="titanic-train"\)' "flow titanic-train"
has "$(cat $flows/train.py 2>/dev/null)" "titanic_eda.clean(_joined)?\(|eda.clean(_joined)?\(" "cleans with titanic_eda (per source since REQ-028)"
has "$(cat $flows/train.py 2>/dev/null)" "log_to_mlflow\(" "registers with titanic_model.log_to_mlflow"
has "$(cat $flows/train.py 2>/dev/null)" 'CHAMPION = "champion"' "promotes with the alias champion"
has "$(cat $flows/register.py)" 'name="titanic-train"' "deployment titanic-train registered"
has "$(cat $flows/titanic.py)" 'run_deployment\(\s*"titanic-train/titanic-train"|titanic-train/titanic-train' "titanic-load-db starts titanic-train when it loaded rows"
# The shared modules also pass their own tests with the worker's versions (Python 3.11, pandas
# of flows/uv.lock), not only with JupyterLab's.
venv="${XDG_CACHE_HOME:-$HOME/.cache}/ai-dev-local-infra-starter/prefect-flows-venv"
if log="$(cd kubernetes/apps/prefect/flows && PYTHONDONTWRITEBYTECODE=1 UV_PROJECT_ENVIRONMENT="$venv" \
  mise exec -- uv run -q --frozen python -m pytest -q -rs -p no:cacheprovider ../../titanic-code 2>&1)" &&
  ! grep -q "skipped" <<<"$log"; then
  ok "titanic_eda and titanic_model tests pass with the worker's dependencies"
else
  no "titanic_eda and titanic_model tests pass with the worker's dependencies"
  tail -20 <<<"$log"
fi
exit $fail
