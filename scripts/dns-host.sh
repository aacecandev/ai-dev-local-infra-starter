#!/usr/bin/env bash
# REQ-002 / T-008 — Split DNS on the host: systemd-resolved sends only *.ai.local.test to the
# libvirt dnsmasq, which answers with the Gateway IP. Other names are not affected.
#   dns-host.sh setup    configure the libvirt bridge (sudo)
#   dns-host.sh remove   revert the bridge to its defaults (sudo)
#   dns-host.sh status   read-only
# The setting lives on the bridge link: it is lost when the libvirt network is recreated or the
# host reboots. Rerun setup (mise run up does it).
#
# Test overrides (default to the real system): DNS_HOST_RESOLVECTL, DNS_HOST_VIRSH, DNS_HOST_SUDO.
set -euo pipefail

DOMAIN="${CA_DOMAIN:?CA_DOMAIN is not set (defined in mise.toml)}"
NETWORK="${DNS_HOST_NETWORK:-ai-dev}"
RESOLVECTL="${DNS_HOST_RESOLVECTL:-resolvectl}"
VIRSH="${DNS_HOST_VIRSH:-virsh -c qemu:///system}"
SUDO="${DNS_HOST_SUDO-sudo}"

log() { printf '[dns:host] %s\n' "$1"; }
as_root() { if [[ -n "$SUDO" ]]; then "$SUDO" "$@"; else "$@"; fi; }

bridge() {
  local b
  b="$($VIRSH net-info "$NETWORK" 2>/dev/null | awk '/^Bridge:/ {print $2}')"
  [[ -n "$b" ]] || { echo "libvirt network '$NETWORK' not found or inactive: run 'mise run tofu:apply'" >&2; exit 1; }
  echo "$b"
}
server() { $VIRSH net-dumpxml "$NETWORK" | sed -nE "s/.*<ip address='([^']+)'.*/\1/p" | head -1; }
configured() { "$RESOLVECTL" domain "$1" 2>/dev/null | grep -qw -- "~$DOMAIN"; }

case "${1:-}" in
  setup)
    br="$(bridge)"
    if configured "$br"; then
      log "already configured: ~$DOMAIN -> $br"
      exit 0
    fi
    ip="$(server)"
    as_root "$RESOLVECTL" dns "$br" "$ip"
    as_root "$RESOLVECTL" domain "$br" "~$DOMAIN"
    as_root "$RESOLVECTL" default-route "$br" false
    log "configured: ~$DOMAIN -> $ip on $br"
    ;;
  remove)
    br="$(bridge)"
    as_root "$RESOLVECTL" revert "$br"
    log "reverted $br"
    ;;
  status)
    br="$(bridge)"
    if configured "$br"; then echo "configured (~$DOMAIN on $br)"; else echo "not configured"; fi
    ;;
  *)
    echo "usage: $0 setup|remove|status" >&2
    exit 2
    ;;
esac
