#!/usr/bin/env bash
# REQ-002 / T-010 — Spec: specs/requirements.md#REQ-002
# infra-base installs OpenEBS LocalPV hostpath as the default StorageClass, nothing else.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
doc() { awk -v k="kind: $1" 'BEGIN{RS="---"} index($0, k"\n") {print}' <<<"$out"; }
has() { if grep -qE "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }

if ! out="$(mise exec -- kubectl kustomize kubernetes/infra-base 2>&1)"; then
  echo "FAIL kubernetes/infra-base does not build: $out"; exit 1
fi

ns="$(doc Namespace)"
has "$ns" "name: openebs$" "namespace openebs"
has "$ns" "pod-security.kubernetes.io/enforce: privileged" "namespace allows the hostPath helper pods"

repo="$(doc OCIRepository)"
has "$repo" "url: oci://ghcr.io/openebs/charts/openebs$" "chart from the OpenEBS OCI registry"
has "$repo" "tag: 4.6.2$" "chart pinned to 4.6.2"

hr="$(doc HelmRelease)"
has "$hr" "namespace: openebs$" "HelmRelease in openebs"
has "$hr" "isDefaultClass: true" "openebs-hostpath is the default StorageClass"
has "$hr" "name: openebs-hostpath$" "StorageClass name openebs-hostpath"
has "$hr" "basePath: /var/mnt/openebs$" "volumes under /var/mnt (visible to the Talos kubelet)"
for engine in mayastor zfs-localpv lvm-localpv loki alloy; do
  has "$(grep -A1 "^    $engine:" <<<"$hr")" "enabled: false" "$engine disabled"
done
exit $fail
