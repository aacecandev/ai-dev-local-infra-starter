#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2329  # assertions are single-quoted on purpose and evaluated by t()
# REQ-008 / T-002 — Spec: specs/requirements.md#REQ-008
# Runs secrets:init in an isolated dir and checks outputs, permissions, CA constraints and idempotency.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

# Load pinned tools on PATH, then override mise [env] so nothing touches the real .secrets/.
eval "$(mise env -s bash)"
real_before="$(find .secrets -type f -exec sha256sum {} + 2>/dev/null | sort)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export SECRETS_DIR="$tmp/s" SOPS_AGE_KEY_FILE="$tmp/s/age.key" CA_DOMAIN="ai.local.test"
fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
t() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

scripts/secrets-init.sh >/dev/null
t "age key exists with mode 600" '[[ $(stat -c %a "$SOPS_AGE_KEY_FILE") == 600 ]]'
t "secrets dir mode 700"         '[[ $(stat -c %a "$SECRETS_DIR") == 700 ]]'
t ".sops.yaml targets the key"   'grep -q "$(age-keygen -y "$SOPS_AGE_KEY_FILE")" "$SECRETS_DIR/.sops.yaml"'
t "CA is a CA"                   'openssl x509 -in "$SECRETS_DIR/ca.crt" -noout -ext basicConstraints | grep -q "CA:TRUE"'
t "CA name-constrained"          'openssl x509 -in "$SECRETS_DIR/ca.crt" -noout -ext nameConstraints | grep -q "DNS:ai.local.test"'
t "secrets created in isolated dir only" '[[ -f "$SECRETS_DIR/ca.crt" && "$real_before" == "$(find .secrets -type f -exec sha256sum {} + 2>/dev/null | sort)" ]]'
t "no plaintext CA key on disk"  '! grep -rq "BEGIN PRIVATE KEY" "$SECRETS_DIR"'
t "CA key decrypts and matches"  'k=$(cd "$SECRETS_DIR" && sops decrypt --input-type json --output-type binary ca.key.sops | openssl pkey -pubout) && [[ -n $k && $k == $(openssl x509 -in "$SECRETS_DIR/ca.crt" -noout -pubkey) ]]'

# REQ-009 / T-013: OpenBao static unseal key (32 bytes) and admin password, SOPS-encrypted
dec() { (cd "$SECRETS_DIR" && sops decrypt --input-type json --output-type binary "$1"); }
t "OpenBao unseal key is 32 bytes (base64)" '[[ $(dec openbao-unseal.key.sops | base64 -d | wc -c) == 32 ]]'
t "OpenTofu state passphrase >= 32 chars (pbkdf2 needs 16)" '[[ $(dec tofu-state-passphrase.sops | wc -c) -ge 32 ]]'
t "OpenTofu state passphrase encrypted at rest" 'grep -q "\"sops\"" "$SECRETS_DIR/tofu-state-passphrase.sops"'
t "OpenBao admin password >= 32 chars" '[[ $(dec openbao-admin-password.sops | wc -c) -ge 32 ]]'
t "OpenBao admin password has no trailing newline" '[[ $(dec openbao-admin-password.sops | tail -c 1 | od -An -tx1 | tr -d " ") != 0a ]]'
t "OpenBao secrets encrypted at rest"  'grep -q "\"sops\"" "$SECRETS_DIR/openbao-unseal.key.sops" && grep -q "\"sops\"" "$SECRETS_DIR/openbao-admin-password.sops"'

# shellcheck disable=SC2034  # used inside an eval'd assertion
before="$(sha256sum "$SECRETS_DIR"/age.key "$SECRETS_DIR"/ca.crt "$SECRETS_DIR"/ca.key.sops "$SECRETS_DIR"/.sops.yaml "$SECRETS_DIR"/openbao-unseal.key.sops "$SECRETS_DIR"/openbao-admin-password.sops)"
scripts/secrets-init.sh >/dev/null
t "rerun changes nothing"        '[[ "$before" == "$(sha256sum "$SECRETS_DIR"/age.key "$SECRETS_DIR"/ca.crt "$SECRETS_DIR"/ca.key.sops "$SECRETS_DIR"/.sops.yaml "$SECRETS_DIR"/openbao-unseal.key.sops "$SECRETS_DIR"/openbao-admin-password.sops)" ]]'

rm "$SECRETS_DIR/ca.key.sops"
t "incomplete CA is refused"     '! scripts/secrets-init.sh >/dev/null 2>&1'
exit $fail
