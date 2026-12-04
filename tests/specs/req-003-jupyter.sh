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
has "$(doc ExternalSecret jupyter-token)" "refreshPolicy: CreatedOnce" "UI token generated once"
has "$(doc PushSecret jupyter-token)" "remoteKey: platform/jupyter/token" "UI token copied to OpenBao"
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
hasnt "$out" "jupyter-s3|AWS_ACCESS_KEY_ID|s3.ai.local.test" "no S3 wiring for now"
has "$(doc PersistentVolumeClaim jupyter-home)" "storageClassName: openebs-hostpath" "home on openebs-hostpath"
has "$(doc HTTPRoute jupyter)" "- jupyter.ai.local.test" "JupyterLab at jupyter.ai.local.test"
# T-026: one Jupyter for both modes; OpenTofu's gpu-settings ConfigMap sets the values.
has "$dep" 'runtimeClassName: \$\{JUPYTER_RUNTIME_CLASS\}' "runtime class comes from gpu-settings"
has "$dep" 'nvidia.com/gpu: "?\$\{JUPYTER_GPUS\}"?$' "GPU request comes from gpu-settings"
has "$(doc ConfigMap gitea-provision)" "kustomize.toolkit.fluxcd.io/substitute: disabled" "gitea-provision script is not touched by Flux substitution"
for mode in "runc 0 quay.io/jupyter/scipy-notebook:2026-11-29" "nvidia 1 quay.io/jupyter/pytorch-notebook:cuda13-pytorch-2.14.1"; do
  read -r rc gpus img <<<"$mode"
  if r="$(JUPYTER_IMAGE=$img JUPYTER_RUNTIME_CLASS=$rc JUPYTER_GPUS=$gpus mise exec -- flux envsubst --strict <<<"$(grep -v -e '^---$' -e 'substitute: disabled' <<<"$dep")" 2>&1)" \
     && grep -q "runtimeClassName: $rc$" <<<"$r" && [[ $(grep -c "image: $img$" <<<"$r") == 2 ]] && grep -qE "nvidia.com/gpu: \"?$gpus\"?$" <<<"$r"; then
    ok "Jupyter renders with $rc / $gpus"
  else no "Jupyter renders with $rc / $gpus: $r"; fi
done
exit $fail
