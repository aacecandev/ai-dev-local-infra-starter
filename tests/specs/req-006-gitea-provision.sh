#!/usr/bin/env bash
# REQ-006, REQ-010 / T-017, T-030 — Spec: specs/requirements.md#REQ-006, #REQ-010
# tofu-controller creates the Gitea user jupyter and its API token; the token reaches
# OpenBao (secret/platform/gitea/jupyter) and only exists elsewhere in an encrypted state.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"

users="$(doc Terraform gitea-users)"
has "$users" "path: ./kubernetes/apps/gitea/tofu-users" "Terraform gitea-users runs apps/gitea/tofu-users"
has "$(grep -A2 'dependsOn:' <<<"$users")" "name: gitea$" "gitea-users waits for the credentials module"
token="$(doc Terraform gitea-token)"
has "$token" "path: ./kubernetes/apps/gitea/tofu-token" "Terraform gitea-token runs apps/gitea/tofu-token"
has "$(grep -A2 'dependsOn:' <<<"$token")" "name: gitea-users$" "gitea-token waits for the user"

m="$(cat kubernetes/apps/gitea/tofu-users/*.tf 2>/dev/null || true)"
has "$m" 'ephemeral "vault_kv_secret_v2" "admin"' "admin credentials read ephemerally (never in state)"
has "$m" 'resource "gitea_user" "jupyter"' "creates the Gitea user jupyter"
has "$m" 'admin += false' "jupyter is not a Gitea admin"
has "$m" 'name += "platform/gitea/jupyter-user"' "jupyter password stored in OpenBao"
has "$m" 'data_json_wo' "password written write-only"

t="$(cat kubernetes/apps/gitea/tofu-token/*.tf 2>/dev/null || true)"
has "$t" 'ephemeral "vault_kv_secret_v2" "jupyter"' "jupyter password read ephemerally"
has "$t" 'resource "gitea_token" "jupyter"' "creates the API token as jupyter"
has "$t" '"write:repository"' "token can push to repositories"
hasnt "$t" 'write:admin|"all"|sudo' "token has no admin scope"
has "$t" 'name += "platform/gitea/jupyter"' "token stored in secret/platform/gitea/jupyter"

# The curl provisioning Job and its in-cluster credentials are gone.
gitea="$(awk 'BEGIN{RS="---"} /\n  namespace: gitea\n/' <<<"$out")"
hasnt "$gitea" "name: gitea-provision|name: gitea-jupyter-token|kind: PushSecret" "no provisioning Job, token Secret or PushSecret in gitea"
hasnt "$(doc Password gitea-jupyter)" "Password" "jupyter password generator removed"
exit $fail
