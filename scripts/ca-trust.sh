#!/usr/bin/env bash
# REQ-008 / T-012 — Trust the project's local CA on the host (Debian/Ubuntu ca-certificates).
#   ca-trust.sh trust     install $SECRETS_DIR/ca.crt into the system store (sudo)
#   ca-trust.sh untrust   remove it (sudo)
#   ca-trust.sh status    read-only
# The CA is name-constrained to ai.local.test (secrets:init), so trusting it cannot affect other
# domains. Browsers with their own store (Firefox, Chrome NSS) are not covered.
#
# Test overrides (default to the real system): CA_TRUST_DIR, CA_TRUST_SUDO, CA_TRUST_UPDATE.
set -euo pipefail

SECRETS_DIR="${SECRETS_DIR:?SECRETS_DIR is not set (defined in mise.toml)}"
TRUST_DIR="${CA_TRUST_DIR:-/usr/local/share/ca-certificates}"
SUDO="${CA_TRUST_SUDO-sudo}"
UPDATE="${CA_TRUST_UPDATE:-update-ca-certificates}"
SRC="$SECRETS_DIR/ca.crt"
DST="$TRUST_DIR/ai-dev-local-ca.crt"

log() { printf '[ca:trust] %s\n' "$1"; }
as_root() { if [[ -n "$SUDO" ]]; then "$SUDO" "$@"; else "$@"; fi; }
refresh() { as_root sh -c "$UPDATE" >/dev/null; }

case "${1:-}" in
  trust)
    [[ -f "$SRC" ]] || { echo "missing $SRC: run 'mise run secrets:init'" >&2; exit 1; }
    if [[ -f "$DST" ]] && cmp -s "$SRC" "$DST"; then
      log "already trusted: $DST"
      exit 0
    fi
    as_root install -m 644 "$SRC" "$DST"
    refresh
    log "trusted: $DST"
    ;;
  untrust)
    if [[ ! -e "$DST" ]]; then
      log "not trusted, nothing to remove"
      exit 0
    fi
    as_root rm -f "$DST"
    refresh
    log "removed: $DST"
    ;;
  status)
    if [[ -f "$DST" ]] && [[ -f "$SRC" ]] && cmp -s "$SRC" "$DST"; then
      echo "trusted ($DST)"
    elif [[ -f "$DST" ]]; then
      echo "trusted, but differs from $SRC: run 'mise run ca:trust'"
    else
      echo "not trusted"
    fi
    ;;
  *)
    echo "usage: $0 trust|untrust|status" >&2
    exit 2
    ;;
esac
