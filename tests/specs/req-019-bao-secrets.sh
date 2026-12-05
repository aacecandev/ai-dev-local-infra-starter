#!/usr/bin/env bash
# REQ-019 / T-055 — Spec: specs/requirements.md#REQ-019
# mise run bao:secrets: pick an OpenBao secret with fzf and print it.
# Patterns match literal $VARS in the script.
# shellcheck disable=SC2016
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }

has "$(mise tasks ls 2>/dev/null)" "^bao:secrets " "task bao:secrets exists"
has "$(cat mise.toml)" '^fzf = "[0-9]+\.[0-9]+\.[0-9]+"' "fzf pinned in mise.toml"
s="$(cat scripts/bao-secrets.sh)"
has "$s" 'sops decrypt .*openbao-admin-password.sops \|' "admin password piped from SOPS"
has "$s" "read -r PW; bao login -method=userpass -token-only" "password read from stdin in the pod (not in a process list)"
hasnt "$s" 'password=\$\(|BAO_TOKEN=\$token|-e BAO_TOKEN' "no password or token on a command line"
has "$s" "trap .*bao token revoke -self" "token revoked on exit"
has "$s" 'walk\(\)' "walks every path under secret/"
has "$s" 'print\(\\"fields:\\"' "preview shows field names only, not values"
has "$s" 'fzf --filter=' "non-interactive mode for scripts and tests"
exit $fail
