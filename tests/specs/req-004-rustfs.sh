#!/usr/bin/env bash
# REQ-003, REQ-004 / T-016 — Spec: specs/requirements.md#REQ-004
# The RustFS Operator (infra-platform) runs RustFS as a Tenant (platform-config) that also
# provisions the datasets bucket, the datasets-rw policy and the jupyter user.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

# Operator (infra-platform)
out="$(mise exec -- kubectl kustomize kubernetes/infra-platform)"
has "$(doc Namespace rustfs-system)" "pod-security.kubernetes.io/enforce: restricted" "namespace rustfs-system is restricted"
has "$(doc HelmRepository rustfs-operator)" "url: https://operator.rustfs.com$" "operator chart repository"
op="$(doc HelmRelease rustfs-operator)"
has "$op" "version: 0.0.9$" "operator chart pinned to 0.0.9"
has "$op" "sts:" "STS configured"
has "$(awk '/sts:/{f=1} f&&/enabled:/{print; exit}' <<<"$op")" "enabled: false" "STS off (its TLS names are outside the local CA's domain)"
has "$(awk '/console:/{f=1} f&&/enabled:/{print; exit}' <<<"$op")" "enabled: false" "operator console off"

# Tenant (platform-config)
out="$(mise exec -- kubectl kustomize kubernetes/platform-config)"
has "$(doc Namespace rustfs)" "pod-security.kubernetes.io/enforce: restricted" "namespace rustfs is restricted"
hasnt "$out" "kind: HelmRelease" "no standalone RustFS chart any more"
t="$(doc Tenant rustfs)"
has "$t" "image: rustfs/rustfs:1.0.7$" "RustFS image pinned"
has "$t" "name: rustfs-admin" "admin credentials from the rustfs-admin Secret"
hasnt "$out" "name: rustfs-root$" "old rustfs-root Secret (RUSTFS_* keys, CreatedOnce) is gone"
has "$t" "storageClassName: openebs-hostpath" "data on openebs-hostpath"
has "$t" "storage: 20Gi" "20 GiB volume"
has "$t" "- name: datasets$" "bucket datasets"
has "$t" "- datasets-rw" "jupyter user gets the datasets-rw policy"
has "$t" "name: rustfs-jupyter" "jupyter credentials from the rustfs-jupyter Secret"
pol="$(doc ConfigMap rustfs-datasets-rw)"
has "$pol" 'arn:aws:s3:::datasets/\*' "policy limited to the datasets bucket"
hasnt "$pol" '"s3:\*"|arn:aws:s3:::\*"' "policy grants no wildcard access"
has "$(doc Password rustfs-admin)" "- accesskey" "root generator creates accesskey/secretkey"
has "$(doc ExternalSecret rustfs-admin)" "refreshPolicy: CreatedOnce" "root credentials generated once"
js="$(doc ExternalSecret rustfs-jupyter)"
has "$js" "refreshPolicy: CreatedOnce" "jupyter credentials generated once"
has "$js" 'accesskey: [a-z0-9-]{8,}$' "jupyter access key has at least 8 characters (RustFS minimum)"
ps="$(doc PushSecret rustfs-admin)"
has "$ps" "remoteKey: platform/rustfs/admin" "admin credentials copied to OpenBao (new entry; platform/rustfs/root held the RUSTFS_* keys)"
has "$(doc PushSecret rustfs-jupyter)" "remoteKey: platform/rustfs/jupyter" "jupyter credentials copied to OpenBao"
has "$(doc HTTPRoute rustfs-s3)" "name: rustfs-io" "S3 route to the Tenant's io Service"
con="$(doc HTTPRoute rustfs-console)"
has "$con" "name: rustfs-console" "console route to the Tenant's console Service"
has "$con" "- rustfs.ai.local.test" "console at rustfs.ai.local.test"
exit $fail
