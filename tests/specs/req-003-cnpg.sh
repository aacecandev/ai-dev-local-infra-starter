#!/usr/bin/env bash
# REQ-003 / T-015 — Spec: specs/requirements.md#REQ-003
# infra-platform installs the CloudNativePG operator (databases for Gitea and other apps).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/infra-platform)"
ns="$(doc Namespace cnpg-system)"
has "$ns" "name: cnpg-system" "namespace cnpg-system"
has "$ns" "pod-security.kubernetes.io/enforce: restricted" "cnpg-system is restricted"
repo="$(doc OCIRepository cloudnative-pg)"
has "$repo" "url: oci://ghcr.io/cloudnative-pg/charts/cloudnative-pg$" "chart from the CloudNativePG OCI registry"
has "$repo" "tag: 0.29.2$" "chart pinned to 0.29.2 (operator 1.30.2)"
hr="$(doc HelmRelease cloudnative-pg)"
has "$hr" "namespace: cnpg-system" "HelmRelease in cnpg-system"
has "$hr" "retries: 3" "install/upgrade remediation"
exit $fail
