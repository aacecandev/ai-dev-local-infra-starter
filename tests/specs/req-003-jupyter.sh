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
has "$dep" "image: quay.io/jupyter/scipy-notebook:2026-11-29" "image pinned"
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
exit $fail
