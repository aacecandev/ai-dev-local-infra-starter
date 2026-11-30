#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2329  # assertions are single-quoted on purpose and evaluated by t()
# REQ-008 / T-012 — Spec: specs/requirements.md#REQ-008
# Exercises ca-trust.sh trust/untrust/status against a temp trust dir: never touches the system store.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/store" "$tmp/secrets"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null \
  -out "$tmp/secrets/ca.crt" -days 1 -subj "/CN=test CA" 2>/dev/null
export SECRETS_DIR="$tmp/secrets" CA_TRUST_DIR="$tmp/store" CA_TRUST_SUDO="" \
       CA_TRUST_UPDATE="sh -c 'echo x >> $tmp/updates'"
C=scripts/ca-trust.sh
T="$tmp/store/ai-dev-local-ca.crt"
fail=0
t() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
updates() { if [[ -f "$tmp/updates" ]]; then wc -l < "$tmp/updates"; else echo 0; fi; }

t "status before: not trusted"          '$C status | grep -q "not trusted"'
$C trust >/dev/null
t "trust installs the CA"               'cmp -s "$T" "$SECRETS_DIR/ca.crt"'
t "installed CA is world-readable (644)" '[[ $(stat -c %a "$T") == 644 ]]'
t "trust refreshes the store once"      '[[ $(updates) == 1 ]]'
$C trust >/dev/null
t "rerun changes nothing"               '[[ $(updates) == 1 ]]'
t "status after: trusted"               '$C status | grep -q "^trusted"'
$C untrust >/dev/null
t "untrust removes the CA"              '[[ ! -e "$T" ]]'
t "untrust refreshes the store"         '[[ $(updates) == 2 ]]'
$C untrust >/dev/null
t "untrust twice changes nothing"       '[[ $(updates) == 2 ]]'
rm "$SECRETS_DIR/ca.crt"
t "missing ca.crt is refused"           '! $C trust >/dev/null 2>&1'
t "unknown command is refused"          '! $C bogus >/dev/null 2>&1'
exit $fail
