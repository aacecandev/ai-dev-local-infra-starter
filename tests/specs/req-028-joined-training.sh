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

# --- criterion 3: real test set, joined training, promotion ---------------------------------
code=kubernetes/apps/titanic-code
has "$(cat $code/titanic_model.py)" "def split_joined" "fixed real test split in the shared module"
has "$(cat $code/titanic_eda.py)" "def clean_joined" "each source cleaned apart"
has "$(cat $flows/train.py)" "FROM titanic.joined" "titanic-train reads titanic.joined"
has "$(cat $flows/train.py)" 'champion.get\("test_sha256"\) != test_fingerprint' "promotion compares on the same real test set"
nb="$(python3 -c "import json,sys;print(''.join(''.join(c['source']) for c in json.load(open(sys.argv[1]))['cells']))" kubernetes/apps/jupyter/notebooks/titanic.ipynb)"
has "$nb" "FROM titanic.joined" "the notebook trains on titanic.joined"
has "$nb" "tm.split_joined\(" "the notebook tests on the real passengers only"
if log="$(cd $flows && PYTHONDONTWRITEBYTECODE=1 UV_PROJECT_ENVIRONMENT="$venv" \
  mise exec -- uv run -q --frozen python -m pytest -q -rs -p no:cacheprovider -k "req_028" test_train.py ../../titanic-code 2>&1)" &&
  ! grep -q "skipped" <<<"$log"; then
  ok "training and shared-module tests pass against a real MLflow"
else
  no "training and shared-module tests pass against a real MLflow"
  tail -20 <<<"$log"
fi

# --- criterion 4: mise run titanic:synthetic -----------------------------------------------
has "$(cat mise.toml)" '\[tasks."titanic:synthetic"\]' "mise task titanic:synthetic"
fake="$(mktemp -d)"; trap 'rm -rf "$fake"' EXIT
printf '#!/bin/sh\necho "kubectl $*" >> "%s/calls"\n' "$fake" > "$fake/kubectl"; chmod +x "$fake/kubectl"
run() { PATH="$fake:$PATH" scripts/titanic-synthetic.sh "$@" >/dev/null 2>&1; }
run 2000 42 && has "$(cat "$fake/calls")" "^kubectl -n prefect exec deploy/prefect-worker -- prefect deployment run titanic-synthetic/titanic-synthetic --param num_rows=2000 --param seed=42$" "rows and seed passed to the deployment"
: > "$fake/calls"; run && has "$(cat "$fake/calls")" "num_rows=891$" "defaults: 891 rows, random seed (no seed parameter)"
for bad in "0" "abc" "10 -1" "10 x" "1 2 3"; do
  # shellcheck disable=SC2086 # word-split on purpose: each case is a whole argument list
  code=0; run $bad || code=$?
  if [ "$code" = 2 ]; then ok "rejects '$bad' (exit 2)"; else no "rejects '$bad' (exit 2, got $code)"; fi
done

exit "$fail"
