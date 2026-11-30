#!/usr/bin/env bash
# REQ-003 / T-016 (install only) — Spec: specs/requirements.md#REQ-003
# platform-config installs RustFS (standalone) with generated root credentials and HTTPS routes.
# Buckets, users and access keys are out of scope for now.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/platform-config)"

has "$(doc Namespace rustfs)" "pod-security.kubernetes.io/enforce: restricted" "namespace rustfs is restricted"
has "$(doc HelmRepository rustfs)" "url: https://charts.rustfs.com$" "chart repository charts.rustfs.com"
hr="$(doc HelmRelease rustfs)"
has "$hr" "version: 1.0.7$" "chart pinned to 1.0.7"
has "$hr" "existingSecret: rustfs-root" "root credentials from the rustfs-root Secret"
has "$hr" "storageClassName|name: openebs-hostpath" "data on openebs-hostpath"
has "$hr" "type: RuntimeDefault" "seccomp RuntimeDefault (restricted)"
hasnt "$hr" "allowInsecureDefaults: true" "no default rustfsadmin credentials"
gen="$(doc Password rustfs-root)"
has "$gen" "- RUSTFS_ACCESS_KEY" "generator creates the access key"
has "$gen" "- RUSTFS_SECRET_KEY" "generator creates the secret key"
es="$(doc ExternalSecret rustfs-root)"
has "$es" "refreshPolicy: CreatedOnce" "credentials generated once, never rotated by surprise"
has "$es" "name: rustfs-root" "ExternalSecret writes the rustfs-root Secret"
has "$(doc HTTPRoute rustfs-s3)" "- s3.ai.local.test" "S3 API at s3.ai.local.test"
con="$(doc HTTPRoute rustfs-console)"
has "$con" "- rustfs.ai.local.test" "console at rustfs.ai.local.test"
has "$con" "replaceFullPath: /rustfs/console/" "/ redirects to the console path (/rustfs/console/)"
hasnt "$out" "kind: Bucket|mc mb|add-service-accounts" "no buckets or access keys yet"
exit $fail
