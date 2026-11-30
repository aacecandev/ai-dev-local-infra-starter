#!/usr/bin/env bash
# REQ-003..006, REQ-008 / T-018, T-019, T-021 — Spec: specs/requirements.md
# Single-user JupyterLab over HTTPS that reads its S3 key and Gitea token from OpenBao and trusts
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
# T-019: S3 key from OpenBao
s3="$(doc ExternalSecret jupyter-s3)"
has "$s3" "key: platform/rustfs/jupyter" "S3 key read from secret/platform/rustfs/jupyter"
has "$s3" "name: openbao" "through the openbao ClusterSecretStore"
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
has "$dep" "s3fs\\[boto3\\]==2026.9.0" "s3fs pinned, with the boto3 that matches its aiobotocore"
hasnt "$dep" "boto3==" "boto3 not pinned separately (conflicts with aiobotocore)"
has "$dep" "AWS_ENDPOINT_URL" "S3 endpoint configured"
has "$dep" "value: https://s3.ai.local.test" "S3 over HTTPS"
has "$s3" "AWS_ACCESS_KEY_ID:" "Secret exposes AWS_ACCESS_KEY_ID"
has "$(grep -A2 'envFrom:' <<<"$dep")" "name: jupyter-s3" "S3 keys loaded from the jupyter-s3 Secret"
for v in SSL_CERT_FILE REQUESTS_CA_BUNDLE AWS_CA_BUNDLE GIT_SSL_CAINFO; do
  has "$dep" "name: $v" "$v points at the bundle with the local CA"
done
has "$dep" "credential.https://gitea.ai.local.test.helper" "git credential helper for Gitea"
hasnt "$dep" "http.sslVerify|GIT_SSL_NO_VERIFY|--insecure" "TLS verification never disabled"
has "$dep" "type: RuntimeDefault" "seccomp RuntimeDefault (restricted)"
has "$dep" "runAsUser: 1000" "runs as jovyan (1000)"
has "$(doc PersistentVolumeClaim jupyter-home)" "storageClassName: openebs-hostpath" "home on openebs-hostpath"
has "$(doc HTTPRoute jupyter)" "- jupyter.ai.local.test" "JupyterLab at jupyter.ai.local.test"
exit $fail
