#!/usr/bin/env bash
# REQ-015 / T-049 — Spec: specs/requirements.md#REQ-015
# Flux Web UI as a standalone, read-only deployment; the operator's embedded UI is off.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/platform-config)"
op_version="$(sed -nE 's/^ *flux_operator_version *= *"v([0-9.]+)"/\1/p' iac/flux.tf)"
has "$(doc OCIRepository flux-web)" "tag: ${op_version}$" "chart pinned to the operator version ($op_version)"
has "$(doc OCIRepository flux-web)" "url: oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator" "flux-operator chart"
hr="$(doc HelmRelease flux-web)"
has "$hr" "serverOnly: true" "standalone UI server (web.serverOnly)"
has "$hr" "installCRDs: false" "CRDs stay with the operator"
has "$hr" "fullnameOverride: flux-web" "Service and ServiceAccount flux-web"
hasnt "$hr" "authentication|flux-web-admin|anonymous:|userActions" "anonymous read-only: no identity mapped to actions"
has "$(doc HTTPRoute flux-web)" "flux.ai.local.test" "HTTPRoute flux.ai.local.test"
has "$(grep -A3 'backendRefs' <<<"$(doc HTTPRoute flux-web)")" "port: 9080" "route to the UI port 9080"
cnp="$(doc CiliumNetworkPolicy flux-web-from-gateway)"
has "$cnp" "- ingress$" "the Gateway (Cilium identity ingress) may reach flux-web despite Flux's allow-egress policy"
has "$cnp" 'port: "9080"' "only on the UI port"
has "$(cat iac/flux.tf)" 'name: WEB_SERVER_PORT\\n          value: \\"0\\"' "operator's embedded UI off (WEB_SERVER_PORT=0)"
exit $fail
