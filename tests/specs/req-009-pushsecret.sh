#!/usr/bin/env bash
# REQ-009 / T-016, T-017 — Spec: specs/requirements.md#REQ-009
# External Secrets writes generated credentials into OpenBao, only under secret/platform/.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$3"; }

ip="$(mise exec -- kubectl kustomize kubernetes/infra-platform)"
# The ESO policy: read everywhere under secret/, write only under secret/platform/.
pol="$(awk '/sys\/policies\/acl\/external-secrets/{p=1} p{print} p&&/^ *EOP$/{exit}' <<<"$ip")"
has "$pol" 'path "secret/data/platform/\*"' "policy has a platform/ write path"
has "$(grep -A2 'path "secret/data/platform/\*"' <<<"$pol")" '"create", "update"' "platform/ is writable (create, update)"
has "$(grep -A2 'path "secret/metadata/platform/\*"' <<<"$pol")" '"create", "update"' "platform/ metadata is writable (ESO marks entries it manages)"
has "$(grep -A2 'path "secret/data/\*"' <<<"$pol")" 'capabilities = \["read"\]' "everything else stays read-only"
hasnt "$pol" '"delete"|"sudo"' "no delete or sudo for ESO"

check_push() { # namespace secret remoteKey
  local out ps
  out="$(mise exec -- kubectl kustomize "kubernetes/$4")"
  ps="$(doc PushSecret "$2" "$out")"
  has "$ps" "namespace: $1" "PushSecret $2 in $1"
  has "$ps" "name: openbao" "PushSecret $2 targets the openbao ClusterSecretStore"
  has "$ps" "remoteKey: $3$" "PushSecret $2 writes $3"
  has "$ps" "updatePolicy: IfNotExists" "PushSecret $2 never overwrites an existing value"
  has "$ps" "deletionPolicy: None" "PushSecret $2 keeps the OpenBao entry when removed"
}
check_push gitea gitea-admin platform/gitea/admin apps
check_push gitea gitea-db-app platform/gitea/db apps
check_push rustfs rustfs-admin platform/rustfs/admin platform-config
check_push rustfs rustfs-jupyter platform/rustfs/jupyter platform-config
exit $fail
