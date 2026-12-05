#!/usr/bin/env bash
# REQ-019 — Browse the OpenBao secrets of the apps with fzf and print the chosen one.
# Usage: mise run bao:secrets [-- <query>]   (query pre-fills the fzf search)
# Without a terminal (scripts, tests) it prints the best match of <query> instead of opening fzf.
# Logs in as `admin` (password from .secrets/openbao-admin-password.sops, passed over stdin, never
# in a process list or the pod environment), lists every KV v2 path under secret/, lets you pick
# one with fzf (preview: field names only) and prints it with `bao kv get`. The token is revoked
# on exit.
# The bao commands run in the pod's shell: their $VARS are single-quoted on purpose.
# shellcheck disable=SC2016
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

kubectl get pod -n openbao openbao-0 >/dev/null 2>&1 || {
  echo "OpenBao is not reachable: is the cluster up (mise run up)?" >&2
  exit 1
}
command -v fzf >/dev/null || {
  echo "fzf not found: run 'mise install'" >&2
  exit 1
}

bao() { kubectl exec -i -n openbao openbao-0 -c openbao -- sh -c "$1"; }

token="$(cd .secrets && sops decrypt --input-type json --output-type binary openbao-admin-password.sops |
  bao 'read -r PW; bao login -method=userpass -token-only username=admin password="$PW"')"
[[ -n "$token" ]] || {
  echo "OpenBao login as admin failed" >&2
  exit 1
}
trap 'printf "%s\n" "$token" | bao "read -r BAO_TOKEN; export BAO_TOKEN; bao token revoke -self" >/dev/null 2>&1 || true' EXIT

# Every secret path (leaves) under secret/, walked inside the pod in one exec.
paths="$(printf '%s\n' "$token" | bao '
read -r BAO_TOKEN; export BAO_TOKEN
walk() {
  bao kv list -format=json "secret/$1" 2>/dev/null | tr -d "[]\" " | tr "," "\n" | while read -r k; do
    [ -n "$k" ] || continue
    case "$k" in */) walk "$1$k" ;; *) echo "$1$k" ;; esac
  done
}
walk ""')"
[[ -n "$paths" ]] || {
  echo "No secrets under secret/" >&2
  exit 1
}

if [[ ! -t 0 || ! -t 1 ]]; then
  [[ -n "${1:-}" ]] || {
    echo "No terminal: pass a query (mise run bao:secrets -- <query>)" >&2
    exit 1
  }
  choice="$(sort <<<"$paths" | fzf --filter="$1" | head -n 1 || true)"
  [[ -n "$choice" ]] || {
    echo "No secret matches '$1'" >&2
    exit 1
  }
  printf '%s\n' "$token" | bao "read -r BAO_TOKEN; export BAO_TOKEN; bao kv get secret/$choice"
  exit 0
fi

# The preview shows field names only, never values; values are printed after the choice.
export BAO_FZF_TOKEN="$token"
choice="$(sort <<<"$paths" | fzf --query="${1:-}" --prompt='secret/' \
  --header='Enter: print the secret · Esc: quit' \
  --preview='printf "%s\n" "$BAO_FZF_TOKEN" | kubectl exec -i -n openbao openbao-0 -c openbao -- sh -c "read -r BAO_TOKEN; export BAO_TOKEN; bao kv get -format=json secret/{}" | python3 -I -c "import json,sys; d=json.load(sys.stdin)[\"data\"]; print(\"fields:\", \", \".join(sorted(d[\"data\"]))); print(\"version:\", d[\"metadata\"][\"version\"])"' \
  --preview-window=down,4)" || exit 0
unset BAO_FZF_TOKEN

printf '%s\n' "$token" | bao "read -r BAO_TOKEN; export BAO_TOKEN; bao kv get secret/$choice"
