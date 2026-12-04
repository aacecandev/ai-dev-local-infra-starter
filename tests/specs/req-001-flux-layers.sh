#!/usr/bin/env bash
# REQ-001 / T-006 — Spec: specs/requirements.md#REQ-001, specs/design.md (Flux layers)
# The Flux entry point builds and declares the layers in dependsOn order.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
build() { mise exec -- kubectl kustomize "$1" 2>&1; }

if out="$(build kubernetes/flux/cluster)"; then ok "kubernetes/flux/cluster builds"; else no "kubernetes/flux/cluster: $out"; fi

# layer:path:dependsOn
for spec in infra-base:: infra-platform::infra-base \
            platform-config::infra-platform apps::platform-config; do
  IFS=: read -r name _ dep <<<"$spec"
  doc="$(awk -v n="  name: $name" 'BEGIN{RS="---"} index($0, n"\n") {print}' <<<"$out")"
  [[ -n "$doc" ]] || { no "layer $name missing"; continue; }
  if grep -q "path: ./kubernetes/$name$" <<<"$doc"; then ok "$name path"; else no "$name path"; fi
  if grep -q "wait: true" <<<"$doc"; then ok "$name waits for health"; else no "$name wait"; fi
  if [[ -n "$dep" ]]; then
    if grep -A1 "dependsOn:" <<<"$doc" | grep -q "name: $dep$"; then ok "$name dependsOn $dep"; else no "$name dependsOn $dep"; fi
  else
    if ! grep -q "dependsOn:" <<<"$doc"; then ok "$name is the first layer"; else no "$name must not depend on anything"; fi
  fi
  if build "kubernetes/$name" >/dev/null; then ok "kubernetes/$name builds"; else no "kubernetes/$name does not build"; fi
done
# infra-gpu is opt-in: OpenTofu adds its Kustomization only in GPU mode (iac/flux.tf, REQ-007).
if ! grep -q "name: infra-gpu$" <<<"$out"; then ok "infra-gpu is not declared in Git"; else no "infra-gpu must come from OpenTofu, not layers.yaml"; fi
# T-026: apps reads Jupyter's GPU settings from OpenTofu's ConfigMap.
apps="$(awk 'BEGIN{RS="---"} index($0, "  name: apps\n") {print}' <<<"$out")"
if grep -A3 "substituteFrom:" <<<"$apps" | grep -q "name: gpu-settings$"; then ok "apps substitutes from gpu-settings"; else no "apps substituteFrom gpu-settings"; fi
rc="$(build kubernetes/infra-base | awk 'BEGIN{RS="---"} index($0, "kind: RuntimeClass") && index($0, "name: runc")')"
if grep -q "^handler: runc$" <<<"$rc"; then ok "infra-base declares RuntimeClass runc"; else no "infra-base RuntimeClass runc"; fi
exit $fail
