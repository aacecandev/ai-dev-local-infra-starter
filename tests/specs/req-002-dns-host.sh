#!/usr/bin/env bash
# shellcheck disable=SC2016  # assertions are single-quoted on purpose and evaluated by t()
# REQ-002 / T-008 — Spec: specs/tasks.md#T-008, specs/design.md (systemd-resolved split DNS)
# Exercises dns-host.sh with fake resolvectl/virsh: never changes the host resolver.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/resolvectl" <<'F'
#!/usr/bin/env bash
echo "$*" >> "$LOG"
case "$1" in
  domain) if [[ $# -eq 2 ]]; then cat "$STATE" 2>/dev/null; else echo "Link (virbr9): $3" > "$STATE"; fi ;;
  revert) rm -f "$STATE" ;;
esac
F
cat > "$tmp/virsh" <<'F'
#!/usr/bin/env bash
case "$*" in
  *net-info*) echo "Bridge:         virbr9" ;;
  *net-dumpxml*) echo "  <ip address='192.168.250.1' prefix='24'>" ;;
esac
F
chmod +x "$tmp/resolvectl" "$tmp/virsh"
export LOG="$tmp/log" STATE="$tmp/state" DNS_HOST_SUDO="" CA_DOMAIN=ai.local.test \
       DNS_HOST_RESOLVECTL="$tmp/resolvectl" DNS_HOST_VIRSH="$tmp/virsh"
D=scripts/dns-host.sh
fail=0
t() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

t "status before: not configured"           '$D status | grep -q "not configured"'
$D setup >/dev/null
t "DNS server from the libvirt network"     'grep -qx "dns virbr9 192.168.250.1" "$LOG"'
t "routing domain ~ai.local.test only"      'grep -qx "domain virbr9 ~ai.local.test" "$LOG"'
t "bridge is not the default route"         'grep -qx "default-route virbr9 false" "$LOG"'
t "status after: configured"                '$D status | grep -q "^configured"'
: > "$LOG"
$D setup >/dev/null
t "rerun changes nothing"                   '! grep -qE "^(dns|domain|default-route) virbr9 " "$LOG"'
$D remove >/dev/null
t "remove reverts the bridge"               'grep -qx "revert virbr9" "$LOG"'
t "status after remove: not configured"     '$D status | grep -q "not configured"'
t "unknown command is refused"              '! $D bogus >/dev/null 2>&1'
exit $fail
