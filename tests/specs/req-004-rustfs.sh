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
hasnt "$(awk 'BEGIN{RS="---"} /\nkind: HelmRelease\n/' <<<"$out")" "namespace: rustfs$|chart: rustfs$" "no standalone RustFS chart any more"
t="$(doc Tenant rustfs)"
has "$t" "image: rustfs/rustfs:[0-9]+\.[0-9]+\.[0-9]+(@sha256:[0-9a-f]{64})?$" "RustFS image pinned"
img="$(sed -n 's/^ *image: //p' <<<"$t" | head -1)"
ack="$(sed -n 's/^ *operator.rustfs.com\/runtime-default-image-ack: "\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' <<<"$t")"
if [[ -n "$img" && "$ack" == "$img" ]]; then ok "runtime-default-image-ack matches the pinned image"
else no "runtime-default-image-ack matches the pinned image (image=$img ack=$ack)"; fi
has "$t" "name: rustfs-admin" "admin credentials from the rustfs-admin Secret"
hasnt "$out" "name: rustfs-root$" "old rustfs-root Secret (RUSTFS_* keys, CreatedOnce) is gone"
has "$t" "storageClassName: openebs-hostpath" "data on openebs-hostpath"
has "$t" "storage: 20Gi" "20 GiB volume"
has "$t" "- name: datasets$" "bucket datasets"
has "$t" "- datasets-rw" "prefect user gets the datasets-rw policy"
# T-043: only Prefect loads data into the bucket; JupyterLab has no RustFS user.
hasnt "$t" "name: jupyter$|rustfs-jupyter" "no RustFS user jupyter"
pol="$(doc ConfigMap rustfs-datasets-rw)"
has "$pol" 'arn:aws:s3:::datasets/\*' "policy limited to the datasets bucket"
hasnt "$pol" '"s3:\*"|arn:aws:s3:::\*"' "policy grants no wildcard access"
# REQ-010 / T-031: credentials generated in OpenBao by OpenTofu (rustfs/tofu); the cluster reads them.
for n in admin prefect; do
  es="$(doc ExternalSecret rustfs-$n)"
  has "$es" "key: platform/rustfs/$n" "rustfs-$n read from secret/platform/rustfs/$n"
  hasnt "$(doc Password rustfs-$n)$(doc PushSecret rustfs-$n)" "Password|PushSecret" "no generator or PushSecret for rustfs-$n"
done
mod="$(cat kubernetes/platform-config/rustfs/tofu/*.tf 2>/dev/null || true)"
has "$(doc Terraform rustfs)" "path: ./kubernetes/platform-config/rustfs/tofu" "Terraform rustfs runs platform-config/rustfs/tofu"
has "$mod" 'name += "platform/rustfs/admin"' "module writes platform/rustfs/admin"
hasnt "$mod" 'platform/rustfs/jupyter' "module writes no platform/rustfs/jupyter"
has "$mod" 'accesskey += "[a-z0-9-]{8,}"' "access keys have at least 8 characters (RustFS minimum)"
hasnt "$mod" 'jupyter-datasets' "no jupyter access key"
has "$(doc HTTPRoute rustfs-s3)" "name: rustfs-io" "S3 route to the Tenant's io Service"
con="$(doc HTTPRoute rustfs-console)"
has "$con" "name: rustfs-console" "console route to the Tenant's console Service"
has "$con" "- rustfs.ai.local.test" "console at rustfs.ai.local.test"
# T-035: the console uses its own host as S3 endpoint (signed GET / to list buckets): only a browser
# page load (Accept: text/html) may be redirected, or the console login fails.
has "$con" 'value: "?\.\*text/html\.\*"?' "only browser page loads of / are redirected to the console"
exit $fail
