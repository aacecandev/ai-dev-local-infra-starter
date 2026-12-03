#!/usr/bin/env bash
# REQ-006 / T-017 — Spec: specs/requirements.md#REQ-006
# A Job creates the Gitea user `jupyter` and an API token for git over HTTPS; the token is
# stored in a Secret and copied to OpenBao.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"

has "$(doc ExternalSecret gitea-jupyter)" "username: jupyter" "jupyter user password generated in the cluster"
cm="$(doc ConfigMap gitea-provision)"
has "$cm" "/api/v1/admin/users" "creates the jupyter user as admin"
has "$cm" 'admin\\?":false' "jupyter is not a Gitea admin"
has "$cm" "/api/v1/users/jupyter/tokens" "creates the API token"
has "$cm" "write:repository" "token can push to repositories"
hasnt "$cm" "write:admin|\"all\"|Sudo" "token has no admin scope"
has "$cm" "gitea-jupyter-token" "token stored in the gitea-jupyter-token Secret"
role="$(doc Role gitea-provision)"
has "$role" "- secrets" "Job may only write Secrets"
hasnt "$role" "- pods|- \"\\*\"|- '\\*'" "Role grants nothing beyond Secrets"
job="$(doc Job gitea-provision)"
has "$job" "image: curlimages/curl:8.23.0" "Job uses curl 8.23.0"
has "$job" "serviceAccountName: gitea-provision" "Job runs as gitea-provision"
has "$job" "kustomize.toolkit.fluxcd.io/force: enabled" "Flux recreates the Job when it changes"
has "$job" "type: RuntimeDefault" "seccomp RuntimeDefault (restricted)"
ps="$(doc PushSecret gitea-jupyter-token)"
has "$ps" "remoteKey: platform/gitea/jupyter$" "token copied to secret/platform/gitea/jupyter"
has "$ps" "updatePolicy: Replace" "a recreated token replaces the OpenBao copy"
exit $fail
