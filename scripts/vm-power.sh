#!/usr/bin/env bash
# REQ-033 — Stop the environment without destroying it, and start it again.
#   stop:  graceful Talos shutdown (services stop, disks unmount), then wait until libvirt reports
#          the VM "shut off". Falls back to an ACPI shutdown when the Talos API does not answer.
#   start: start the libvirt network and VM if needed, then wait until the node is Ready.
# The VM disk is kept, so OpenBao data (PVC on openebs-hostpath) survives; OpenBao unseals itself
# on start with the static seal key (docs/guides/openbao.md).
#
# Test overrides: VM_POWER_TIMEOUT (seconds, default 300), VM_POWER_POLL (seconds, default 5).
set -euo pipefail

uri="${LIBVIRT_DEFAULT_URI:-qemu:///system}"
name="${TF_VAR_name:-ai-dev}"
vm="$name-node"
node_ip="192.168.200.10"
timeout="${VM_POWER_TIMEOUT:-300}"
poll="${VM_POWER_POLL:-5}"

state() { virsh -c "$uri" domstate "$vm" 2>/dev/null | head -1 || true; }

wait_for() { # wait_for <description> <command...>
  local what="$1"; shift
  local deadline=$(( SECONDS + timeout ))
  until "$@"; do
    if (( SECONDS >= deadline )); then
      echo "ERROR: $what not reached after ${timeout}s" >&2
      return 1
    fi
    sleep "$poll"
  done
}

is_off() { [[ "$(state)" == "shut off" ]]; }
node_ready() { kubectl get node "$vm" --request-timeout=5s 2>/dev/null | grep -qw Ready; }

case "${1:-}" in
  stop)
    current="$(state)"
    if [[ -z "$current" ]]; then echo "ERROR: VM $vm not found (run: mise run up)" >&2; exit 1; fi
    if [[ "$current" == "shut off" ]]; then echo "VM $vm is already stopped"; exit 0; fi
    echo "Shutting down $vm (Talos graceful shutdown)..."
    if ! talosctl -n "$node_ip" shutdown --force --wait=false; then
      echo "Talos API did not answer: sending an ACPI shutdown instead"
      virsh -c "$uri" shutdown "$vm"
    fi
    wait_for "VM $vm shut off" is_off
    echo "VM $vm stopped; disk and data kept. Start it again with: mise run start"
    ;;
  start)
    current="$(state)"
    if [[ -z "$current" ]]; then echo "ERROR: VM $vm not found (run: mise run up)" >&2; exit 1; fi
    if [[ "$(virsh -c "$uri" net-info "$name" 2>/dev/null | awk '/^Active:/ {print $2}')" != "yes" ]]; then
      virsh -c "$uri" net-start "$name"
    fi
    if [[ "$current" != "running" ]]; then virsh -c "$uri" start "$vm"; fi
    echo "Waiting for node $vm to be Ready..."
    wait_for "node $vm Ready" node_ready
    echo "Node $vm Ready; Flux reconciles the rest in a few minutes (flux get kustomizations)"
    ;;
  *)
    echo "Usage: $0 stop|start" >&2
    exit 2
    ;;
esac
