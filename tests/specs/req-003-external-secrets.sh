#!/usr/bin/env bash
# REQ-003, REQ-009 / T-014 — Spec: specs/requirements.md#REQ-009 (criterion 3)
# External Secrets Operator reads OpenBao KV through Kubernetes auth with a read-only role.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }

ip="$(mise exec -- kubectl kustomize kubernetes/infra-platform)"
pc="$(mise exec -- kubectl kustomize kubernetes/platform-config)"

# Operator (infra-platform)
has "$ip" "url: oci://ghcr.io/external-secrets/charts/external-secrets$" "ESO chart from its OCI registry"
has "$ip" "tag: 2.15.0$" "ESO chart pinned to 2.15.0"
has "$ip" "name: external-secrets$" "release named external-secrets (ServiceAccount external-secrets)"
has "$ip" "pod-security.kubernetes.io/enforce: restricted" "external-secrets namespace is restricted"

# OpenBao self-init: read-only policy + Kubernetes auth role for ESO
has "$ip" 'path += "sys/policies/acl/external-secrets"' "self-init creates the external-secrets policy"
has "$ip" 'path "secret/data/\*"' "policy covers KV v2 data"
has "$ip" 'capabilities = \["read"\]' "policy is read-only"
has "$ip" 'path += "auth/kubernetes/role/external-secrets"' "self-init creates the ESO Kubernetes role"
has "$ip" 'bound_service_account_names += \["external-secrets"\]' "role bound to the ESO ServiceAccount"
has "$ip" 'bound_service_account_namespaces += \["external-secrets"\]' "role bound to the external-secrets namespace"

# Store (platform-config)
has "$pc" "apiVersion: external-secrets.io/v1$" "ClusterSecretStore uses external-secrets.io/v1"
has "$pc" "kind: ClusterSecretStore" "ClusterSecretStore declared"
has "$pc" "server: http://openbao.openbao.svc:8200$" "store points at the in-cluster OpenBao"
has "$pc" "path: secret$" "store reads the secret/ mount"
has "$pc" 'version: v2$' "KV version 2"
has "$pc" "role: external-secrets$" "store authenticates with the ESO role"
exit $fail
