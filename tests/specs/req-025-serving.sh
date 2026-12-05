#!/usr/bin/env bash
# REQ-025 / T-066..T-068 — Spec: specs/requirements.md#REQ-025
# Inference API for the Titanic champion.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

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
  # The worker's resolved versions (transitive ones included).
  want="$(grep -oE "^$p==[0-9.]+" kubernetes/apps/prefect/flows/requirements.txt || echo "$p==missing")"
  has "$(cat $img/pyproject.toml)" "\"$want\"" "$p pinned like the training flow ($want)"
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

# --- criterion 3: image automation without commits -----------------------------------------
out="$(mise exec -- kubectl kustomize kubernetes/apps)"
prov="$(doc ResourceSetInputProvider serving-image)"
has "$prov" "type: OCIArtifactTag" "provider reads the image tags"
has "$prov" "url: oci://harbor.ai.local.test/mlops/serving" "from Harbor mlops/serving"
has "$prov" "semver:" "highest semver tag"
has "$prov" "name: serving-ca" "trusts the local CA"
rs="$(doc ResourceSet serving)"
has "$rs" "name: serving-image" "ResourceSet takes the provider's inputs"
# kustomize folds the long scalar onto two lines: compare it unfolded.
has "$(tr '\n' ' ' <<<"$rs" | tr -s ' ')" "image: harbor.ai.local.test/mlops/serving:<< inputs.tag >>@<< inputs.digest >>" "Deployment pinned to tag and digest"
hasnt "$out" "harbor.ai.local.test/mlops/serving:[0-9]" "no image version committed to Git"

# --- criterion 4: credentials, route, Pod Security -------------------------------------------
has "$(doc Namespace serving)" "pod-security.kubernetes.io/enforce: restricted" "namespace serving is restricted"
has "$rs" "readOnlyRootFilesystem: true" "read-only root filesystem"
has "$rs" "automountServiceAccountToken: false" "no ServiceAccount token"
has "$(doc ExternalSecret harbor-pull)" "key: platform/harbor/pull-robot" "pull secret from OpenBao"
has "$(doc ExternalSecret mlflow-serving)" "key: platform/mlflow/serving" "MLflow user serving from OpenBao"
has "$(cat kubernetes/apps/mlflow/tofu/main.tf)" 'name *= "platform/mlflow/serving"' "tofu writes platform/mlflow/serving"
has "$(doc Job mlflow-users)" "jupyter prefect serving" "users Job creates serving"
hasnt "$(grep -A1 'MLFLOW_MODEL_EDITORS' <<<"$(doc Job mlflow-users)")" "serving" "serving cannot write to the model"
ci="$(cat kubernetes/apps/harbor/tofu-ci/main.tf)"
has "$ci" 'resource "harbor_robot_account" "pull"' "pull robot"
hasnt "$(awk '/resource "harbor_robot_account" "pull"/,/^}/' <<<"$ci")" 'action *= "(push|delete|create|update)"' "pull robot can only pull"
has "$ci" 'name *= "platform/harbor/pull-robot"' "pull robot secret in OpenBao"
has "$(doc HTTPRoute serving)" "serving.ai.local.test" "HTTPRoute serving.ai.local.test"
has "$(cat kubernetes/apps/homepage/config/services.yaml)" "https://serving.ai.local.test" "Homepage button"
if [ ! -e images/hello ]; then ok "test image images/hello removed"; else no "test image images/hello removed"; fi

exit "$fail"
