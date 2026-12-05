#!/usr/bin/env bash
# REQ-027 / T-072, T-073 — Spec: specs/requirements.md#REQ-027
# Prediction log and data drift.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"

# --- criterion 1: prediction log ------------------------------------------------------------
db="$(doc Cluster datasets-db)"
has "$db" "CREATE TABLE serving.predictions" "serving.predictions created by the bootstrap"
has "$db" "GRANT INSERT ON serving.predictions TO serving" "role serving can insert"
hasnt "$db" "GRANT (SELECT|UPDATE|DELETE|ALL)[^\n]* TO serving" "role serving gets nothing else"
has "$db" "name: datasets-db-serving" "role serving managed with its password from OpenBao"
has "$(cat kubernetes/apps/datasets-db/tofu/main.tf)" 'name *= "platform/datasets-db/serving"' "tofu writes platform/datasets-db/serving"
rs="$(doc ResourceSet serving)"
has "$rs" "value: datasets-db-rw.datasets.svc" "API writes to datasets-db"
has "$rs" "value: require" "over TLS"
has "$rs" "name: datasets-db-serving" "with the serving role"
es="$(awk 'BEGIN{RS="---"} /\nkind: ExternalSecret\n/ && /\n  name: datasets-db-serving\n/ && /\n  namespace: serving\n/' <<<"$out")"
has "$es" "PGPASSWORD: " "credentials in namespace serving as libpq variables"
img=images/serving
has "$(cat $img/app.py)" "class PredictionLog" "API logs predictions in the background"
has "$(cat $img/pyproject.toml)" '"psycopg\[binary\]==' "psycopg pinned"
venv="${XDG_CACHE_HOME:-$HOME/.cache}/ai-dev-local-infra-starter/serving-venv"
if log="$(cd $img && PYTHONDONTWRITEBYTECODE=1 UV_PROJECT_ENVIRONMENT="$venv" \
  mise exec -- uv run -q --frozen python -m pytest -q -rs -p no:cacheprovider tests/test_prediction_log.py 2>&1)" &&
  ! grep -q "skipped" <<<"$log"; then
  ok "prediction log tests pass against PostgreSQL with the real bootstrap SQL"
else
  no "prediction log tests pass against PostgreSQL with the real bootstrap SQL"
  tail -20 <<<"$log"
fi

# --- criterion 2: drift flow ---------------------------------------------------------------
flows=kubernetes/apps/prefect/flows
has "$(cat $flows/drift.py)" '@flow\(name="titanic-drift"\)' "flow titanic-drift"
has "$(cat $flows/drift.py)" "DataDriftPreset" "Evidently data drift"
has "$(cat $flows/drift.py)" 'EXPERIMENT = "titanic-monitoring"' "report in MLflow experiment titanic-monitoring"
has "$(cat $flows/drift.py)" "CREATE TABLE IF NOT EXISTS serving.drift" "result table serving.drift"
has "$(cat $flows/register.py)" 'name="titanic-drift", work_pool_name=POOL, cron=' "deployment titanic-drift scheduled"
has "$(cat $flows/pyproject.toml)" '"evidently==[0-9.]+"' "Evidently pinned"
has "$(cat $flows/requirements.txt)" "^evidently==" "Evidently in the worker's requirements"
has "$(doc ConfigMap prefect-flows 2>/dev/null; awk 'BEGIN{RS="---"} /\nkind: ConfigMap\n/ && /drift.py:/' <<<"$out")" "drift.py:" "drift.py shipped to the worker"
venv="${XDG_CACHE_HOME:-$HOME/.cache}/ai-dev-local-infra-starter/prefect-flows-venv"
if log="$(cd $flows && PYTHONDONTWRITEBYTECODE=1 UV_PROJECT_ENVIRONMENT="$venv" \
  mise exec -- uv run -q --frozen python -m pytest -q -rs -p no:cacheprovider test_drift.py 2>&1)" &&
  ! grep -q "skipped" <<<"$log"; then
  ok "drift flow tests pass against PostgreSQL and MLflow"
else
  no "drift flow tests pass against PostgreSQL and MLflow"
  tail -20 <<<"$log"
fi

# --- criterion 3: Grafana -------------------------------------------------------------------
plat="$(mise exec -- kubectl kustomize kubernetes/platform-config)"
hr="$(awk 'BEGIN{RS="---"} /\nkind: HelmRelease\n/ && /\n  name: kube-prometheus-stack\n/' <<<"$plat")"
# In the apps layer: the reader credentials are generated there, and a not-ready object in
# platform-config would block it (wait: true) while apps waits for platform-config.
ds="$(awk 'BEGIN{RS="---"} /\nkind: ExternalSecret\n/ && /\n  name: grafana-datasets-reader\n/' <<<"$out")"
hasnt "$plat" "name: grafana-datasets-reader" "datasource Secret not in platform-config"
has "$ds" "type: grafana-postgresql-datasource" "Grafana datasource for datasets-db"
has "$ds" 'grafana_datasource: "1"' "rendered as a Secret the datasource sidecar loads"
has "$ds" "key: platform/datasets-db/reader" "reader credentials from OpenBao"
# The reader credentials come from the apps layer, which runs after this one: Grafana must not
# wait for them (a Secret it mounts or reads at start would block platform-config forever).
hasnt "$hr" "grafana-datasets-reader|envFromSecrets|additionalDataSources" "Grafana does not depend on the reader Secret at start"
alert="$(awk 'BEGIN{RS="---"} /\nkind: ConfigMap\n/ && /grafana_alert: "1"/' <<<"$plat")"
has "$alert" "title: TitanicDatasetDrift" "Grafana alert on dataset drift"
has "$alert" "FROM serving.drift" "alert reads the drift results"
has "$(cat kubernetes/apps/serving/dashboard.json)" "FROM serving.drift" "dashboard shows the drift results"
hasnt "$(cat kubernetes/apps/serving/dashboard.json)" '\$' "no \$ in the dashboard (the apps layer substitutes variables)"

exit "$fail"
