#!/usr/bin/env bash
# REQ-003, REQ-006, REQ-008 / T-018, T-021 — Spec: specs/requirements.md
# Single-user JupyterLab over HTTPS that reads its Gitea token from OpenBao and trusts
# the local CA.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"

has "$(doc Namespace jupyter)" "pod-security.kubernetes.io/enforce: restricted" "namespace jupyter is restricted"
# T-021: Gitea token from OpenBao
git="$(doc ExternalSecret jupyter-git)"
has "$git" "key: platform/gitea/jupyter" "Gitea token read from secret/platform/gitea/jupyter"
# UI token
has "$(doc ExternalSecret jupyter-token)" "key: platform/jupyter/token" "UI token read from OpenBao (REQ-010)"
# Local CA
has "$(doc Certificate jupyter-ca)" "name: openbao" "local CA obtained from a cert-manager Certificate"
dep="$(doc Deployment jupyter)"
has "$dep" 'image: \$\{JUPYTER_IMAGE\}' "image comes from gpu-settings"
hasnt "$dep" "image: quay.io/" "no hard-coded Jupyter image"
for v in SSL_CERT_FILE REQUESTS_CA_BUNDLE GIT_SSL_CAINFO; do
  has "$dep" "name: $v" "$v points at the bundle with the local CA"
done
has "$dep" "credential.https://gitea.ai.local.test.helper" "git credential helper for Gitea"
hasnt "$dep" "http.sslVerify|GIT_SSL_NO_VERIFY|--insecure" "TLS verification never disabled"
has "$dep" "type: RuntimeDefault" "seccomp RuntimeDefault (restricted)"
has "$dep" "runAsUser: 1000" "runs as jovyan (1000)"
has "$dep" "enableServiceLinks: false" "no Service env vars (JUPYTER_PORT would break Jupyter)"
has "$(doc PersistentVolumeClaim jupyter-home)" "storageClassName: openebs-hostpath" "home on openebs-hostpath"
has "$(doc HTTPRoute jupyter)" "- jupyter.ai.local.test" "JupyterLab at jupyter.ai.local.test"
# T-026: one Jupyter for both modes; OpenTofu's gpu-settings ConfigMap sets the values.
has "$dep" 'runtimeClassName: \$\{JUPYTER_RUNTIME_CLASS\}' "runtime class comes from gpu-settings"
has "$dep" 'nvidia.com/gpu: "?\$\{JUPYTER_GPUS\}"?$' "GPU request comes from gpu-settings"
# apps substitutes ${VAR} in every manifest: only the gpu-settings variables may appear, unless the
# object opts out (kustomize.toolkit.fluxcd.io/substitute: disabled).
vars="$(awk 'BEGIN{RS="---"} !/substitute: disabled/' <<<"$out" | grep -oE '\$\{[A-Za-z0-9_:+-]+' | sort -u | tr '\n' ' ')"
if [[ -z "$(tr ' ' '\n' <<<"$vars" | grep -vE '^(\$\{JUPYTER_(IMAGE|RUNTIME_CLASS|GPUS))?$')" ]]; then ok "apps uses only gpu-settings variables"; else no "unexpected \${...} in apps: $vars"; fi
# Three containers use the image: ca-bundle and seed-notebooks (REQ-013, init) and jupyter.
for mode in "runc 0 quay.io/jupyter/scipy-notebook:2026-11-29" "nvidia 1 quay.io/jupyter/pytorch-notebook:cuda13-pytorch-2.14.1"; do
  read -r rc gpus img <<<"$mode"
  if r="$(JUPYTER_IMAGE=$img JUPYTER_RUNTIME_CLASS=$rc JUPYTER_GPUS=$gpus mise exec -- flux envsubst --strict <<<"$(grep -v -e '^---$' -e 'substitute: disabled' <<<"$dep")" 2>&1)" \
     && grep -q "runtimeClassName: $rc$" <<<"$r" && [[ $(grep -c "image: $img$" <<<"$r") == 3 ]] && grep -qE "nvidia.com/gpu: \"?$gpus\"?$" <<<"$r"; then
    ok "Jupyter renders with $rc / $gpus"
  else no "Jupyter renders with $rc / $gpus: $r"; fi
done
# T-019, T-034: S3 endpoint settings in the environment; the keys are read from OpenBao with hvac
# (policy jupyter), never exported.
hasnt "$(doc ExternalSecret jupyter-s3)" "ExternalSecret" "no jupyter-s3 ExternalSecret (S3 keys stay in OpenBao)"
hasnt "$dep" "AWS_ACCESS_KEY_ID|AWS_SECRET_ACCESS_KEY|name: jupyter-s3" "no S3 keys in the pod environment"
has "$dep" "name: S3_CREDENTIALS_PATH" "notebooks know where the S3 keys are in OpenBao"
has "$dep" "value: https://s3.ai.local.test" "AWS_ENDPOINT_URL is the RustFS S3 endpoint"
has "$dep" "name: AWS_REGION" "AWS_REGION set"
has "$dep" "name: AWS_CA_BUNDLE" "AWS clients trust the local CA"
has "$dep" "name: AWS_CONFIG_FILE" "AWS config file mounted"
has "$(doc ConfigMap jupyter-aws-config)" "addressing_style = path" "path-style S3 (no per-bucket host names)"
# T-020: identity for OpenBao (Kubernetes auth role jupyter).
has "$(doc ServiceAccount jupyter)" "automountServiceAccountToken: false" "ServiceAccount jupyter mounts no API token by default"
has "$dep" "serviceAccountName: jupyter" "pod runs as ServiceAccount jupyter"
has "$dep" "serviceAccountToken:" "short-lived projected token for OpenBao"
has "$dep" "value: https://bao.ai.local.test" "VAULT_ADDR points at OpenBao"
has "$dep" "name: VAULT_ROLE" "role name available to notebooks"
exit $fail
