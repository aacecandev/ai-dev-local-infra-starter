#!/usr/bin/env bash
# REQ-029 / T-080 — Spec: specs/requirements.md#REQ-029, docs/architecture/flux-layers.md
# The ResourceSet apps generates one Flux Kustomization per application, ordered by dependsOn.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
rset=kubernetes/flux/cluster/apps.yaml

# Applications listed in the apps aggregate, in order.
mapfile -t apps < <(awk '/^resources:/{f=1;next} f && /^  - /{print $2}' kubernetes/apps/kustomization.yaml)
[[ ${#apps[@]} -gt 0 ]] || no "no applications listed in kubernetes/apps/kustomization.yaml"

if [[ -f $rset ]] && grep -q "^  - $(basename "$rset")$" kubernetes/flux/cluster/kustomization.yaml; then
  ok "flux/cluster includes $(basename "$rset")"
else
  no "flux/cluster must include $rset"
fi
if out="$(mise exec -- flux-operator build rset -f "$rset" 2>&1)"; then ok "ResourceSet apps renders"; else no "ResourceSet apps: $out"; out=""; fi

doc() { awk -v n="  name: $1" 'BEGIN{RS="---"} index($0, "\nkind: Kustomization\n") && index($0, "\n" n "\n") {print}' <<<"$out"; }
deps() { doc "$1" | awk '/^  dependsOn:/{f=1;next} f && /^  - name: /{print $3;next} {f=0}' | sort | tr '\n' ' '; }

# One Kustomization per listed application, same name and path, health-checked and pruned.
for a in "${apps[@]}"; do
  d="$(doc "$a")"
  [[ -n "$d" ]] || { no "$a: no Kustomization generated"; continue; }
  if grep -q "^  path: ./kubernetes/apps/$a$" <<<"$d"; then ok "$a path"; else no "$a path"; fi
  if grep -q "^  wait: true$" <<<"$d" && grep -q "^  prune: true$" <<<"$d"; then ok "$a waits and prunes"; else no "$a wait/prune"; fi
  if grep -q "name: gpu-settings$" <<<"$d"; then ok "$a substitutes from gpu-settings"; else no "$a substituteFrom gpu-settings"; fi
  if grep -qw platform-config <<<"$(deps "$a")"; then ok "$a dependsOn platform-config"; else no "$a dependsOn platform-config"; fi
  for dep in $(deps "$a"); do
    [[ $dep == platform-config ]] && continue
    if printf '%s\n' "${apps[@]}" | grep -qx "$dep"; then ok "$a dependency $dep is an application"; else no "$a depends on unknown $dep"; fi
  done
done
n="$(grep -c '^kind: Kustomization$' <<<"$out" || true)"
if [[ $n -eq ${#apps[@]} ]]; then ok "$n Kustomizations for ${#apps[@]} applications"; else no "$n Kustomizations for ${#apps[@]} applications"; fi

# Dependencies required by the specification (criterion 2).
for spec in "gitea-actions:gitea" "harbor:gitea" "jupyter:gitea" "prefect:datasets-db mlflow" \
            "serving:datasets-db harbor mlflow gitea-actions"; do
  a="${spec%%:*}"
  for dep in ${spec#*:}; do
    if grep -qw "$dep" <<<"$(deps "$a")"; then ok "$a dependsOn $dep"; else no "$a dependsOn $dep"; fi
  done
done

# No deadlock: an application whose pods mount a ConfigMap of another application cannot be a
# dependency of that application (its pods would wait for a ConfigMap that is only applied once
# they are Ready). titanic-code feeds jupyter and prefect.
for a in "${apps[@]}"; do
  mapfile -t cms < <(mise exec -- kubectl kustomize "kubernetes/apps/$a" 2>/dev/null |
    awk 'BEGIN{RS="---"} index($0, "\nkind: ConfigMap\n") {if (match($0, /\n  name: [a-z0-9-]+/)) print substr($0, RSTART + 9, RLENGTH - 9)}' | sort -u)
  for b in $(deps "$a"); do
    [[ $b == platform-config ]] && continue
    rendered="$(mise exec -- kubectl kustomize "kubernetes/apps/$b" 2>/dev/null)"
    for cm in "${cms[@]}"; do
      if awk -v n="name: $cm" '/configMap:/{f=1;next} f{ if (index($0, n)) hit=1; f=0 } END{exit !hit}' <<<"$rendered"; then
        no "$a dependsOn $b, but $b mounts ConfigMap $cm of $a (deadlock)"
      fi
    done
  done
done
for b in jupyter prefect; do
  if grep -qw "$b" <<<"$(deps titanic-code)"; then no "titanic-code must not depend on $b"; else ok "titanic-code does not wait for $b"; fi
done

# The single apps layer is gone.
layers="$(mise exec -- kubectl kustomize kubernetes/flux/cluster 2>&1)"
if ! awk 'BEGIN{RS="---"} index($0, "\nkind: Kustomization\n") && index($0, "\n  name: apps\n")' <<<"$layers" | grep -q .; then
  ok "no apps Kustomization in the layers"
else
  no "layers.yaml still declares the apps Kustomization"
fi
exit $fail
