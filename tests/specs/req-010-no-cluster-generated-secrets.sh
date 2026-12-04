#!/usr/bin/env bash
# REQ-010 / T-032 — Spec: specs/requirements.md#REQ-010
# OpenBao is the only source of platform credentials: no layer generates a Secret in the
# cluster or pushes one to OpenBao, and External Secrets can only read.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }

all=""
for layer in infra-base infra-platform platform-config apps; do
  all="$all
---
$(mise exec -- kubectl kustomize "kubernetes/$layer")"
done
hasnt "$all" "^kind: PushSecret$" "no PushSecret in any layer"
hasnt "$all" "^kind: Password$|generators.external-secrets.io" "no External Secrets generator in any layer"
hasnt "$all" "creationPolicy: Owner\$(.|\n)*generatorRef" "no ExternalSecret backed by a generator"

ip="$(mise exec -- kubectl kustomize kubernetes/infra-platform)"
pol="$(awk '/sys\/policies\/acl\/external-secrets/{p=1} p{print} p&&/^ *EOP$/{exit}' <<<"$ip")"
has "$(grep -A2 'path "secret/data/\*"' <<<"$pol")" 'capabilities = \["read"\]' "ESO reads secret/data/*"
hasnt "$pol" '"create"|"update"|"delete"|"sudo"|"patch"' "ESO cannot write, delete or sudo"

# JupyterLab UI token: generated in OpenBao by the jupyter module, read by an ExternalSecret.
apps="$(mise exec -- kubectl kustomize kubernetes/apps)"
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$apps"; }
has "$(doc ExternalSecret jupyter-token)" "key: platform/jupyter/token" "jupyter-token read from secret/platform/jupyter/token"
has "$(doc Terraform jupyter)" "path: ./kubernetes/apps/jupyter/tofu" "Terraform jupyter runs apps/jupyter/tofu"
mod="$(cat kubernetes/apps/jupyter/tofu/*.tf 2>/dev/null || true)"
has "$mod" 'name += "platform/jupyter/token"' "module writes platform/jupyter/token"
exit $fail
