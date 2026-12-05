#!/usr/bin/env bash
# REQ-025 / T-066..T-068 — Spec: specs/requirements.md#REQ-025
# Inference API for the Titanic champion.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }

# --- criterion 1: nodes trust the local CA (asserted by iac/tests/talos.tftest.hcl) ----------
has "$(cat iac/talos.tf)" 'kind *= "TrustedRootsConfig"' "Talos TrustedRootsConfig with the local CA"
has "$(cat iac/talos.tf)" 'local.trusted_roots_patch' "patch applied to the node"

# --- criterion 2: the API -------------------------------------------------------------------
img=images/serving
df="$(cat $img/Dockerfile)"
has "$df" "^FROM [^ ]+@sha256:" "base image pinned by digest"
has "$df" "require-hashes" "dependencies installed with hashes"
has "$df" "^USER [0-9]+" "runs as a numeric non-root user"
has "$(cat $img/app.py)" '@app.post\("/predict"\)' "POST /predict"
has "$(cat $img/app.py)" '@app.get\("/model"\)' "GET /model"
has "$(cat $img/app.py)" '@app.get\("/healthz"\)' "GET /healthz"
for p in mlflow-skinny scikit-learn skops; do
  want="$(grep -oE "\"$p==[0-9.]+\"" kubernetes/apps/prefect/flows/pyproject.toml)"
  has "$(cat $img/pyproject.toml)" "$want" "$p pinned like the training flow ($want)"
done
venv="${XDG_CACHE_HOME:-$HOME/.cache}/ai-dev-local-infra-starter/serving-venv"
if log="$(cd $img && PYTHONDONTWRITEBYTECODE=1 UV_PROJECT_ENVIRONMENT="$venv" \
  mise exec -- uv run -q --frozen python -m pytest -q -rs -p no:cacheprovider tests 2>&1)" &&
  ! grep -q "skipped" <<<"$log"; then
  ok "API tests pass against a real MLflow registry"
else
  no "API tests pass against a real MLflow registry"
  tail -20 <<<"$log"
fi

exit "$fail"
