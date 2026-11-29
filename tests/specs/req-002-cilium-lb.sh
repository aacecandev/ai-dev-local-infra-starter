#!/usr/bin/env bash
# REQ-002 / T-023 — Spec: specs/requirements.md#REQ-002, specs/design.md (LB IPAM + L2 announcements)
# infra-base declares the Cilium LoadBalancer IP pool (.200-.250) and the L2 announcement policy.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
doc() { awk -v k="kind: $1" 'BEGIN{RS="---"} index($0, k"\n") {print}' <<<"$out"; }

if ! out="$(mise exec -- kubectl kustomize kubernetes/infra-base 2>&1)"; then
  echo "FAIL kubernetes/infra-base does not build: $out"; exit 1
fi

pool="$(doc CiliumLoadBalancerIPPool)"
if grep -q "apiVersion: cilium.io/v2$" <<<"$pool"; then ok "pool uses cilium.io/v2"; else no "pool missing or wrong apiVersion"; fi
if grep -q "start: 192.168.200.200" <<<"$pool" && grep -q "stop: 192.168.200.250" <<<"$pool"; then
  ok "pool covers 192.168.200.200-250 (outside DHCP .100-.199)"
else no "pool range"; fi

l2="$(doc CiliumL2AnnouncementPolicy)"
if grep -q "apiVersion: cilium.io/v2alpha1$" <<<"$l2"; then ok "L2 policy uses cilium.io/v2alpha1"; else no "L2 policy missing or wrong apiVersion"; fi
if grep -q "loadBalancerIPs: true" <<<"$l2"; then ok "L2 policy announces LoadBalancer IPs"; else no "L2 policy loadBalancerIPs"; fi
if grep -q "externalIPs: false" <<<"$l2"; then ok "L2 policy ignores externalIPs"; else no "L2 policy externalIPs"; fi
if grep -qE "^\s+- \^enp" <<<"$l2"; then ok "L2 policy announces on the VM NIC (enp*)"; else no "L2 policy interfaces"; fi
exit $fail
