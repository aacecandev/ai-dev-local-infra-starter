#!/usr/bin/env bash
# REQ-003 / T-017 — Spec: specs/requirements.md#REQ-003
# apps installs Gitea on a CloudNativePG database, with generated admin credentials and HTTPS.
# Admin/Jupyter tokens in OpenBao are out of scope for now.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"

has "$(doc Namespace gitea)" "pod-security.kubernetes.io/enforce: restricted" "namespace gitea is restricted"
db="$(doc Cluster gitea-db)"
has "$db" "apiVersion: postgresql.cnpg.io/v1" "CloudNativePG Cluster gitea-db"
has "$db" "storageClass: openebs-hostpath" "database on openebs-hostpath"
has "$(doc OCIRepository gitea)" "tag: 12.7.0$" "Gitea chart pinned to 12.7.0"
hr="$(doc HelmRelease gitea)"
for sub in valkey-cluster valkey postgresql-ha postgresql; do
  has "$(grep -A1 "^    $sub:" <<<"$hr")" "enabled: false" "bundled $sub disabled"
done
has "$hr" "DB_TYPE: postgres" "Gitea uses PostgreSQL"
has "$hr" "HOST: gitea-db-rw:5432" "Gitea points at the CNPG read-write Service"
has "$hr" "name: gitea-db-credentials" "database password from the OpenBao-fed Secret (REQ-010)"
has "$hr" "existingSecret: gitea-admin" "admin credentials from gitea-admin"
has "$hr" "ROOT_URL: https://gitea.ai.local.test" "ROOT_URL is the HTTPS endpoint"
has "$hr" "DISABLE_SSH: true" "SSH disabled (Gateway is HTTP/HTTPS only)"
has "$hr" "type: RuntimeDefault" "seccomp RuntimeDefault (restricted)"
hasnt "$hr" "r8sA8CPHD9" "no chart default admin password"
# REQ-010 / T-029: credentials are generated in OpenBao by OpenTofu; the cluster only reads them.
has "$db" "name: gitea-db-credentials" "CNPG bootstraps the app owner from the OpenBao-fed Secret"
has "$(doc ExternalSecret gitea-admin)" "key: platform/gitea/admin" "admin credentials read from OpenBao"
dbes="$(doc ExternalSecret gitea-db-credentials)"
has "$dbes" "key: platform/gitea/db" "database credentials read from OpenBao"
has "$dbes" "type: kubernetes.io/basic-auth" "basic-auth Secret, as CNPG initdb expects"
hasnt "$(doc Password gitea-admin)" "Password" "admin password generator removed"
hasnt "$(doc PushSecret gitea-admin)$(doc PushSecret gitea-db-app)" "PushSecret" "admin and database PushSecrets removed"
tf="$(doc Terraform gitea)"
has "$tf" "path: ./kubernetes/apps/gitea/tofu" "Terraform gitea runs the module in apps/gitea/tofu"
mod="$(cat kubernetes/apps/gitea/tofu/*.tf 2>/dev/null || true)"
has "$mod" 'name += "platform/gitea/admin"' "module writes platform/gitea/admin"
has "$mod" 'name += "platform/gitea/db"' "module writes platform/gitea/db"
has "$mod" 'username = "gitea_admin"' "admin user gitea_admin"
has "$mod" 'username = "app"' "database owner app (Gitea USER)"
has "$(doc HTTPRoute gitea)" "- gitea.ai.local.test" "Gitea at gitea.ai.local.test"
exit $fail
