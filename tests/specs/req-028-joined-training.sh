#!/usr/bin/env bash
# REQ-028 / T-075..T-078 — Spec: specs/requirements.md#REQ-028
# Training on original + synthetic data, evaluated on real passengers.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }

flows=kubernetes/apps/prefect/flows
out="$(mise exec -- kubectl kustomize kubernetes/apps)"

# --- criterion 1: realistic synthetic passengers --------------------------------------------
has "$(cat $flows/synthetic.py)" 'DEFAULT = "tvae"' "TVAE by default"
has "$(cat $flows/titanic.py)" "eda.clean\(" "fitted on the cleaned rows"
has "$(cat docs/experiments/2026-12-05-synthesizers.md)" "tstr|TSTR" "comparison report"
has "$(awk 'BEGIN{RS="---"} /\nkind: ConfigMap\n/ && /synthetic.py:/' <<<"$out")" "synthetic.py:" "synthetic.py shipped to the worker"
venv="${XDG_CACHE_HOME:-$HOME/.cache}/ai-dev-local-infra-starter/prefect-flows-venv"
if log="$(cd $flows && PYTHONDONTWRITEBYTECODE=1 UV_PROJECT_ENVIRONMENT="$venv" \
  mise exec -- uv run -q --frozen python -m pytest -q -rs -p no:cacheprovider test_synthetic.py 2>&1)" &&
  ! grep -q "skipped" <<<"$log"; then
  ok "generator tests pass (real SDV fits)"
else
  no "generator tests pass (real SDV fits)"
  tail -20 <<<"$log"
fi

# --- criterion 2: titanic.joined -----------------------------------------------------------
has "$(cat $flows/datasets_db.py)" "def rebuild_joined" "titanic-load-db rebuilds titanic.joined"
has "$(cat $flows/datasets_db.py)" "UNION ALL SELECT source_key" "original plus synthetic, with their source"
has "$(cat $flows/titanic.py)" 'done\["original"\] or done\["synthetic"\]' "rebuilt and retrained when new rows arrived"
if log="$(cd $flows && PYTHONDONTWRITEBYTECODE=1 UV_PROJECT_ENVIRONMENT="$venv" \
  mise exec -- uv run -q --frozen python -m pytest -q -rs -p no:cacheprovider -k req_028 test_load_db.py test_titanic.py 2>&1)" &&
  ! grep -q "skipped" <<<"$log"; then
  ok "joined tests pass against PostgreSQL"
else
  no "joined tests pass against PostgreSQL"
  tail -20 <<<"$log"
fi

exit "$fail"
