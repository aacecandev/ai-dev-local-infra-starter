#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2001  # assertions are single-quoted on purpose and evaluated by check()
# REQ-033 — Spec: specs/requirements.md#REQ-033 (stop and start without destroying the environment)
# Runs scripts/vm-power.sh with fake virsh/talosctl/kubectl: touches nothing real.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
repo="$PWD"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
export LOG="$tmp/log" VM_POWER_POLL=0.2 VM_POWER_TIMEOUT=1 PATH="$tmp/bin:$PATH"
cat > "$tmp/bin/virsh" <<'F'
#!/usr/bin/env bash
echo "virsh $*" >> "$LOG"
case "$3" in
  domstate) [[ -n "${NO_VM:-}" ]] && exit 1; cat "$LOG.state" 2>/dev/null || echo running ;;
  net-info) echo "Active:         ${NET_ACTIVE:-yes}" ;;
  shutdown) echo "shut off" > "$LOG.state" ;;
  start) echo running > "$LOG.state" ;;
esac
F
cat > "$tmp/bin/talosctl" <<'F'
#!/usr/bin/env bash
echo "talosctl $*" >> "$LOG"
[[ -n "${TALOS_DOWN:-}" ]] && exit 1
[[ -z "${NEVER_OFF:-}" ]] && echo "shut off" > "$LOG.state"; exit 0
F
cat > "$tmp/bin/kubectl" <<'F'
#!/usr/bin/env bash
echo "kubectl $*" >> "$LOG"
[[ -n "${NOT_READY:-}" ]] && exit 1; echo "ai-dev-node   Ready   control-plane"
F
chmod +x "$tmp/bin/"*
fail=0
t() { # t <name> <state> <env...> -- <args> ; then expectations via globals rc/out
  local name="$1" st="$2"; shift 2
  local envs=(); while [[ "$1" != -- ]]; do envs+=("$1"); shift; done; shift
  : > "$LOG"; rm -f "$LOG.state"; [[ "$st" != - ]] && echo "$st" > "$LOG.state"
  set +e; out="$(env "${envs[@]}" "$repo/scripts/vm-power.sh" "$@" 2>&1)"; rc=$?; set -e
}
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; echo "$out" | sed 's/^/     /'; fail=1; fi; }

t stop running -- stop
check "stop: graceful Talos shutdown without drain, exits 0" '[[ $rc == 0 ]] && grep -q "talosctl -n 192.168.200.10 shutdown --force --wait=false" "$LOG"'
check "stop: never destroys (no tofu, no virsh destroy/undefine)" '! grep -qE "destroy|undefine|vol-delete" "$LOG"'
check "stop: says disk and data are kept" '[[ $out == *"disk and data kept"* ]]'
t stop-fallback running TALOS_DOWN=1 -- stop
check "stop: ACPI shutdown when Talos API is down" '[[ $rc == 0 ]] && grep -q "virsh -c qemu:///system shutdown ai-dev-node" "$LOG"'
t stop-timeout running NEVER_OFF=1 -- stop
check "stop: fails when the VM never shuts off" '[[ $rc != 0 && $out == *"not reached"* ]]'
t stop-idempotent "shut off" -- stop
check "stop: already stopped is a no-op" '[[ $rc == 0 ]] && ! grep -q talosctl "$LOG"'
t start "shut off" NET_ACTIVE=no -- start
check "start: starts network and VM, waits for Ready" '[[ $rc == 0 ]] && grep -q "net-start ai-dev" "$LOG" && grep -q "virsh -c qemu:///system start ai-dev-node" "$LOG" && grep -q "kubectl get node ai-dev-node" "$LOG"'
t start-running running -- start
check "start: running VM is not started again" '[[ $rc == 0 ]] && ! grep -q " start ai-dev-node" "$LOG" && ! grep -q net-start "$LOG"'
t start-notready "shut off" NOT_READY=1 -- start
check "start: fails when the node never becomes Ready" '[[ $rc != 0 && $out == *"Ready not reached"* ]]'
t novm - NO_VM=1 -- start
check "no VM: tells to run mise run up" '[[ $rc != 0 && $out == *"mise run up"* ]]'
check "mise tasks stop and start call vm-power.sh" 'grep -A2 "^\[tasks.stop\]" mise.toml | grep -q "vm-power.sh stop" && grep -A2 "^\[tasks.start\]" mise.toml | grep -q "vm-power.sh start"'
exit "$fail"
