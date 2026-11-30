#!/usr/bin/env bash
# REQ-009 / T-013 — Spec: specs/requirements.md#REQ-009
# infra-platform deploys OpenBao with static-seal auto-unseal and declarative self-initialization.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }

if ! out="$(mise exec -- kubectl kustomize kubernetes/infra-platform 2>&1)"; then
  echo "FAIL kubernetes/infra-platform does not build: $out"; exit 1
fi

has "$out" "url: oci://ghcr.io/openbao/charts/openbao$" "chart from the OpenBao OCI registry"
has "$out" "tag: 0.30.8$" "chart pinned to 0.30.8"
ns_openbao="$(awk 'BEGIN{RS="---"} /kind: Namespace\n/ && /\n  name: openbao\n/' <<<"$out")"
if [[ -z "$ns_openbao" ]]; then ok "namespace openbao comes from Talos (iac/openbao.tf), not Flux"; else no "namespace openbao must not be created by Flux"; fi
has "$out" 'current_key += "file:///openbao/bootstrap/unseal.key"' "static seal reads the bootstrap unseal key"
has "$out" "secretName: openbao-bootstrap" "bootstrap Secret mounted"
has "$out" 'path += "sys/auth/kubernetes"' "self-init enables Kubernetes auth"
has "$out" 'path += "sys/mounts/secret"' "self-init mounts KV at secret/"
has "$out" 'version += "2"' "KV version 2"
has "$out" 'path += "pki/issuers/import/bundle"' "self-init imports the local CA into PKI"
has "$out" 'path += "/openbao/bootstrap/ca-bundle.pem"' "CA bundle read from the mounted file"
has "$out" 'path += "pki/roles/ai-local-test"' "PKI role for ai.local.test"
has "$out" 'allowed_domains += \["ai.local.test"\]' "PKI role limited to ai.local.test"
has "$out" 'require_cn += false' "PKI role accepts SAN-only requests (cert-manager sends no CN)"
has "$out" 'env_var += "BAO_ADMIN_PASSWORD"' "admin password from the environment"
has "$out" "envName: BAO_ADMIN_PASSWORD" "admin password injected from the Secret"
has "$out" "storageClass: openebs-hostpath" "data on the default StorageClass"
has "$out" "runAsNonRoot: true" "pod runs as non-root (restricted)"
has "$out" "type: RuntimeDefault" "seccomp RuntimeDefault (restricted)"
has "$out" "- ALL" "capabilities dropped (restricted)"
has "$out" "enabled: false" "injector disabled"
hasnt "$out" "root_token|BEGIN (EC |)PRIVATE KEY" "no secret material in Git"
exit $fail
