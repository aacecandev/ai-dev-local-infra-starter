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

exit "$fail"
