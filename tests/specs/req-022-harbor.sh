#!/usr/bin/env bash
# REQ-022 / T-061 — Spec: specs/requirements.md#REQ-022
# Harbor registry on RustFS, every credential from OpenBao.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"
hr="$(doc HelmRelease harbor)"

# --- criterion 1: release, route ------------------------------------------------------------
has "$(doc Namespace harbor)" "pod-security.kubernetes.io/enforce: restricted" "namespace harbor is restricted"
has "$hr" "version: 1.19.4" "chart pinned"
has "$hr" "externalURL: https://harbor.ai.local.test" "externalURL"
has "$(grep -A1 '^    trivy:' <<<"$hr")" "enabled: false" "Trivy off"
has "$(doc HTTPRoute harbor)" "harbor.ai.local.test" "HTTPRoute harbor.ai.local.test"

# --- criterion 2: S3 on RustFS --------------------------------------------------------------
has "$hr" "type: s3" "S3 storage"
has "$hr" "bucket: harbor" "bucket harbor"
has "$hr" "regionendpoint: http://rustfs-io.rustfs.svc:9000" "in-cluster RustFS endpoint"
has "$hr" "disableredirect: true" "redirects off (clients never talk to RustFS)"
has "$hr" "existingSecret: harbor-s3" "S3 keys from harbor-s3"
plat="$(mise exec -- kubectl kustomize kubernetes/platform-config)"
tenant="$(awk 'BEGIN{RS="---"} /\nkind: Tenant\n/' <<<"$plat")"
has "$tenant" "- name: harbor$" "RustFS bucket and user harbor"
has "$tenant" "name: rustfs-harbor" "RustFS user harbor keys from OpenBao"
has "$plat" '"Resource": \["arn:aws:s3:::harbor/\*"\]' "policy limited to bucket harbor"
has "$(cat kubernetes/platform-config/rustfs/tofu/main.tf)" 'name *= "platform/rustfs/harbor"' "tofu writes platform/rustfs/harbor"

# --- criterion 3: database, Redis, volumes --------------------------------------------------
db="$(doc Cluster harbor-db)"
has "$db" "database: registry" "CNPG database registry"
has "$db" "name: harbor-db-credentials" "database owner from OpenBao"
has "$hr" "host: harbor-db-rw" "Harbor on harbor-db-rw"
has "$(grep -A2 '^    redis:' <<<"$hr")" "type: internal" "internal Redis"
has "$hr" "storageClass: openebs-hostpath" "volumes on openebs-hostpath"

# --- criterion 4: credentials ---------------------------------------------------------------
tf="$(cat kubernetes/apps/harbor/tofu/main.tf)"
for n in db admin internal registry; do
  has "$tf" "name *= \"platform/harbor/$n\"" "tofu writes platform/harbor/$n"
done
has "$(doc Terraform harbor)" "path: ./kubernetes/apps/harbor/tofu" "Terraform harbor"
for s in harbor-admin harbor-internal harbor-registry-credentials harbor-db-credentials harbor-s3; do
  has "$(doc ExternalSecret "$s")" "name: openbao" "ExternalSecret $s from OpenBao"
done
has "$(doc Certificate harbor-token)" "name: openbao" "token certificate from the OpenBao issuer"
has "$hr" "secretName: harbor-token" "core signs tokens with harbor-token"
hasnt "$hr" "harborAdminPassword|secretKey: [^ ]|password: [^ ]|xsrfKey" "no credential in the values"
values="$(mktemp)"; trap 'rm -f "$values"' EXIT
awk '/^  values:/{f=1;next} f' <<<"$hr" | sed 's/^    //' >"$values"
a="$(mise exec -- helm template harbor harbor --repo https://helm.goharbor.io --version 1.19.4 -n harbor -f "$values" 2>&1)"
b="$(mise exec -- helm template harbor harbor --repo https://helm.goharbor.io --version 1.19.4 -n harbor -f "$values" 2>&1)"
if [ -n "$a" ] && [ "$a" = "$b" ]; then ok "chart generates no credential (two renders are equal)"; else no "chart generates no credential (two renders are equal)"; fi

# --- criterion 5: Homepage, docs ------------------------------------------------------------
has "$(cat kubernetes/apps/homepage/config/services.yaml)" "href: https://harbor.ai.local.test" "Homepage button"
has "$(cat docs/guides/openbao.md)" "platform/harbor/admin" "OpenBao guide lists the Harbor credentials"

exit "$fail"
