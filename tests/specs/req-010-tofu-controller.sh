#!/usr/bin/env bash
# REQ-010 / T-028 — Spec: specs/requirements.md#REQ-010
# tofu-controller runs OpenTofu modules in flux-system; states are encrypted with the passphrase
# from OpenBao; generated values reach OpenBao only through write-only attributes.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/infra-platform)"
has "$(doc OCIRepository tofu-controller)" "url: oci://ghcr.io/flux-iac/charts/tofu-controller" "chart from the OCI registry"
has "$(doc OCIRepository tofu-controller)" "tag: 0.17.0" "chart pinned to 0.17.0"
hr="$(doc HelmRelease tofu-controller)"
has "$hr" "namespace: flux-system" "controller in flux-system (runner ServiceAccount tf-runner there)"
has "$hr" "crds: CreateReplace" "CRDs installed and upgraded"

out="$(mise exec -- kubectl kustomize kubernetes/platform-config)"
es="$(doc ExternalSecret tofu-state-encryption)"
has "$es" "namespace: flux-system" "encryption config in flux-system"
has "$es" "key: platform/tofu/state" "passphrase read from OpenBao"
has "$es" 'key_provider "pbkdf2"' "pbkdf2 key provider"
has "$es" "enforced = true" "unencrypted state or plan is refused"

# Every Terraform object (platform-config and apps): flux-system, encryption env, and modules
# that write only write-only values.
out="$out
---
$(mise exec -- kubectl kustomize kubernetes/apps)"
# shellcheck disable=SC2013 # object names have no spaces
for tf in $(awk 'BEGIN{RS="---"} /\nkind: Terraform\n/' <<<"$out" | sed -nE 's/^  name: (.*)/\1/p'); do
  t="$(doc Terraform "$tf")"
  has "$t" "namespace: flux-system" "Terraform $tf in flux-system"
  has "$t" "name: tofu-state-encryption" "Terraform $tf runner gets TF_ENCRYPTION"
  path="$(sed -nE 's/^  path: \.\/(.*)/\1/p' <<<"$t")"
  mod="$(cat "$path"/*.tf)"
  hasnt "$mod" 'data_json[[:space:]]*=' "module $path writes no readable data_json"
  # A generated value may live in a (still encrypted) state only where a provider needs it as a
  # regular attribute, and the module must say so (REQ-010 criterion 1).
  if grep -qE 'resource "random_(password|string)"' <<<"$mod"; then
    has "$mod" 'REQ-010 exception:' "module $path declares why a generated value is in its state"
  else ok "module $path keeps no generated value in state"; fi
  has "$mod" 'role += "tofu-runner"' "module $path logs in to OpenBao as tofu-runner"
done
exit $fail
