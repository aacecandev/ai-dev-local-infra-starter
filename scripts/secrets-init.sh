#!/usr/bin/env bash
# REQ-001, REQ-008 / T-002 — Spec: specs/requirements.md#REQ-008
# Creates the project-local secrets material. Idempotent: existing files are never overwritten.
#
#   $SECRETS_DIR/age.key        project age identity (private, 0600)
#   $SECRETS_DIR/.sops.yaml     SOPS rules encrypting to that identity
#   $SECRETS_DIR/ca.crt         local CA certificate (public, trusted by host and cluster)
#   $SECRETS_DIR/ca.key.sops    local CA private key, SOPS-encrypted
#   $SECRETS_DIR/openbao-*.sops OpenBao static unseal key and admin password, SOPS-encrypted
set -euo pipefail

SECRETS_DIR="${SECRETS_DIR:?SECRETS_DIR is not set (defined in mise.toml)}"
SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:?SOPS_AGE_KEY_FILE is not set (defined in mise.toml)}"
CA_DOMAIN="${CA_DOMAIN:?CA_DOMAIN is not set (defined in mise.toml)}"
CA_DAYS="${CA_DAYS:-3650}"

log() { printf '[secrets:init] %s\n' "$1"; }

for bin in age-keygen sops openssl; do
  command -v "$bin" >/dev/null || { echo "missing $bin: run 'mise install'" >&2; exit 1; }
done

umask 077
mkdir -p "$SECRETS_DIR"
chmod 700 "$SECRETS_DIR"

# 1. Project age identity
if [[ -f "$SOPS_AGE_KEY_FILE" ]]; then
  log "age key exists, keeping it: $SOPS_AGE_KEY_FILE"
else
  age-keygen -o "$SOPS_AGE_KEY_FILE" 2>/dev/null
  chmod 600 "$SOPS_AGE_KEY_FILE"
  log "age key created: $SOPS_AGE_KEY_FILE"
fi
recipient="$(age-keygen -y "$SOPS_AGE_KEY_FILE")"

# 2. SOPS rules for files under SECRETS_DIR
if [[ -f "$SECRETS_DIR/.sops.yaml" ]]; then
  log ".sops.yaml exists, keeping it"
else
  printf 'creation_rules:\n  - age: %s\n' "$recipient" > "$SECRETS_DIR/.sops.yaml"
  log ".sops.yaml created"
fi

# 3. Local CA, constrained to CA_DOMAIN so trusting it cannot vouch for other domains
if [[ -f "$SECRETS_DIR/ca.crt" && -f "$SECRETS_DIR/ca.key.sops" ]]; then
  log "local CA exists, keeping it"
elif [[ -f "$SECRETS_DIR/ca.crt" || -f "$SECRETS_DIR/ca.key.sops" ]]; then
  echo "incomplete CA in $SECRETS_DIR (only one of ca.crt / ca.key.sops); fix manually" >&2
  exit 1
else
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
    -keyout "$tmp/ca.key" -out "$tmp/ca.crt" -days "$CA_DAYS" \
    -subj "/CN=ai-dev-local CA ($CA_DOMAIN)" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "nameConstraints=critical,permitted;DNS:$CA_DOMAIN,permitted;DNS:.$CA_DOMAIN" 2>/dev/null
  # --filename-override makes sops pick up $SECRETS_DIR/.sops.yaml
  (cd "$SECRETS_DIR" && sops encrypt --input-type binary --output-type json \
    --filename-override ca.key.sops "$tmp/ca.key" > "$tmp/ca.key.sops")
  # Publish both files only after encryption succeeded
  chmod 644 "$tmp/ca.crt"
  mv "$tmp/ca.key.sops" "$SECRETS_DIR/ca.key.sops"
  mv "$tmp/ca.crt" "$SECRETS_DIR/ca.crt"
  log "local CA created: $SECRETS_DIR/ca.crt (key encrypted in ca.key.sops)"
fi

# 4. OpenBao secrets (REQ-009, T-013), SOPS-encrypted, created once:
#    openbao-unseal.key.sops       32-byte static seal key (AES-256-GCM), base64 text so it can
#                                  travel through OpenTofu into a Secret's `data` field unchanged
#    openbao-admin-password.sops   password of the self-initialized `admin` userpass user
#    tofu-state-passphrase.sops    pbkdf2 passphrase that encrypts the tofu-controller OpenTofu
#                                  states (REQ-010); OpenBao stores it at secret/platform/tofu/state
new_secret() { # name generator-command...
  local name="$1"; shift
  if [[ -f "$SECRETS_DIR/$name" ]]; then
    log "$name exists, keeping it"
    return
  fi
  local dir
  dir="$(mktemp -d)"
  "$@" > "$dir/plain"
  (cd "$SECRETS_DIR" && sops encrypt --input-type binary --output-type json \
    --filename-override "$name" "$dir/plain" > "$dir/enc")
  mv "$dir/enc" "$SECRETS_DIR/$name"
  rm -rf "$dir"
  log "$name created"
}
new_secret openbao-unseal.key.sops sh -c 'openssl rand 32 | base64 -w0'
new_secret openbao-admin-password.sops sh -c 'openssl rand -base64 48 | tr -d "\n/+=" | cut -c1-40 | tr -d "\n"'
new_secret tofu-state-passphrase.sops sh -c 'openssl rand -base64 48 | tr -d "\n/+=" | cut -c1-40 | tr -d "\n"'
