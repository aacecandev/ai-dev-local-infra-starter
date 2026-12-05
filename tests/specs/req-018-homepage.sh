#!/usr/bin/env bash
# REQ-018 / T-053 — Spec: specs/requirements.md#REQ-018
# Homepage at home.ai.local.test with a button for every service exposed through an HTTPRoute.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"
has "$(doc Namespace homepage)" "pod-security.kubernetes.io/enforce: restricted" "namespace homepage is restricted"
dep="$(doc Deployment homepage)"
has "$dep" "image: ghcr.io/gethomepage/homepage:v[0-9]+\.[0-9]+\.[0-9]+(@sha256:[0-9a-f]{64})?$" "image pinned"
has "$dep" "value: home.ai.local.test" "HOMEPAGE_ALLOWED_HOSTS is the route host"
has "$(grep -A8 'readinessProbe' <<<"$dep")" "value: home.ai.local.test" "probe sends the allowed Host (the pod IP would get 400)"
has "$dep" "readOnlyRootFilesystem: true" "read-only root filesystem"
has "$dep" "automountServiceAccountToken: false" "no Kubernetes API token"
has "$(doc HTTPRoute homepage)" "- home.ai.local.test" "HTTPRoute home.ai.local.test"
services="$(cat kubernetes/apps/homepage/config/services.yaml)"
has "$(cat kubernetes/apps/homepage/config/kubernetes.yaml)" "mode: disabled" "no cluster integration"

# One button per exposed service: every HTTPRoute hostname in every Flux layer.
hosts="$(for l in infra-base infra-platform platform-config apps; do
  mise exec -- kubectl kustomize "kubernetes/$l" | awk 'BEGIN{RS="---"} /\nkind: HTTPRoute\n/' |
    grep -oE '^ +- [a-z0-9.-]+\.ai\.local\.test$' | sed 's/^ *- //'
done | sort -u | grep -v '^home\.ai\.local\.test$')"
[[ -n "$hosts" ]] || no "found the HTTPRoute hostnames"
for h in $hosts; do
  has "$services" "href: https://$h$" "button for $h"
done
while read -r h; do
  has "$hosts" "^$h$" "button $h points at an existing route"
done < <(grep -oE 'https://[a-z0-9.-]+' <<<"$services" | sed 's#https://##')
exit $fail
