#!/usr/bin/env bash
# REQ-001 / T-007 — One command from nothing to a running cluster (mise run up).
# Idempotent: rerun it after any change; it ends by checking that OpenTofu has nothing left to do.
#   1. secrets:init                    project secrets in .secrets/ (kept if present)
#   2. gpu check (only with a GPU)     every function must already be bound to vfio-pci; OVMF present;
#                                      GPU mode must match the existing cluster
#   3. tofu init + apply               VM, Talos, Cilium, OpenBao bootstrap, Flux
#   4. wait for the node to be Ready (GPU: NVIDIA CDI spec generated)
#   5. talosctl upgrade-k8s            only when Talos reports inline manifest changes
#                                      (a config apply creates new objects but never updates them)
#   6. dns:host                        host resolves *.ai.local.test (sudo)
#   7. tofu plan                       must be empty
# Extra arguments go to tofu apply/plan, e.g. -var flux_ref=refs/heads/<branch>.
# GPU: export TF_VAR_gpu_pci_addresses='["0000:01:00.0","0000:01:00.1"]' after mise run gpu:bind.
#
# Test overrides: UP_SCRIPTS_DIR, UP_IAC_DIR, UP_POLL_SECONDS, UP_NODE_TIMEOUT_POLLS.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="${UP_SCRIPTS_DIR:-$root/scripts}"
IAC="${UP_IAC_DIR:-$root/iac}"

step() { printf '\n[up] %s\n' "$1"; }

step "1/7 project secrets"
"$SCRIPTS/secrets-init.sh"

gpu="${TF_VAR_gpu_pci_addresses:-}"
if [[ -n "$gpu" && "$gpu" != "[]" ]]; then
  step "2/7 GPU bound to vfio-pci"
  status="$("$SCRIPTS/gpu-vfio.sh" status)"
  drivers="$(sed -nE 's/.*Kernel driver in use: *//p' <<<"$status" | sort -u)"
  if [[ "$drivers" != "vfio-pci" ]]; then
    printf '%s\n' "$status" >&2
    echo "GPU is not bound to vfio-pci: run 'mise run gpu:bind', reboot, then 'mise run up'" >&2
    exit 1
  fi
  # With a GPU the VM boots with UEFI (OVMF); SeaBIOS cannot map the GPU's large BAR.
  ovmf="${TF_VAR_ovmf_dir:-/usr/share/OVMF}"
  for f in OVMF_CODE_4M.fd OVMF_VARS_4M.fd; do
    [[ -f "$ovmf/$f" ]] || { echo "missing $ovmf/$f: install the ovmf package (sudo apt install ovmf)" >&2; exit 1; }
  done
else
  step "2/7 GPU: disabled (TF_VAR_gpu_pci_addresses not set)"
fi

# GPU mode selects the Talos image (NVIDIA extensions). Switching it on an existing cluster makes
# OpenTofu delete the base image the running VM disk is backed by, and then fail: the VM would not
# boot again. Only a new cluster can change mode.
want=false
[[ -n "$gpu" && "$gpu" != "[]" ]] && want=true
# tofu output needs the providers: a fresh checkout or a full teardown has no iac/.terraform.
(cd "$IAC" && tofu init -input=false)
# Fail closed: an unreadable state (lock, backend error) must not look like "no cluster".
if ! outputs="$(cd "$IAC" && tofu output -json 2>&1)"; then
  printf '%s\n' "$outputs" >&2
  echo "cannot read the OpenTofu state to check the GPU mode" >&2
  exit 1
fi
have=""
[[ "$outputs" == *'"gpu_enabled"'* ]] && have="$(cd "$IAC" && tofu output -raw gpu_enabled)"
if [[ -n "$have" && "$have" != "$want" ]]; then
  echo "the cluster was created with gpu_enabled=$have, this run asks for $want." >&2
  echo "GPU mode cannot change on an existing cluster: run 'mise run down', then 'mise run up' in the new mode (cluster data is lost)." >&2
  exit 1
fi

cd "$IAC"
step "3/7 OpenTofu"
tofu apply -input=false -auto-approve "$@"

step "4/7 node Ready"
# Right after the bootstrap the API server is not up yet and the node is not registered:
# kubectl wait fails at once in both cases, so poll first (up to 10 min by default).
# poll <error message> <command...>: retry every UP_POLL_SECONDS, give up after UP_NODE_TIMEOUT_POLLS.
poll() {
  local msg="$1" polls="${UP_NODE_TIMEOUT_POLLS:-120}"
  shift
  until "$@"; do
    polls=$((polls - 1))
    (( polls > 0 )) || { echo "$msg" >&2; exit 1; }
    sleep "${UP_POLL_SECONDS:-5}"
  done
}
node_registered() { [[ -n "$(kubectl get nodes -o name 2>/dev/null)" ]]; }
poll "node never registered with the API server" node_registered
kubectl wait --for=condition=Ready node --all --timeout=10m

# GPU, first boot only: Talos loads the NVIDIA module while applying the config, and
# ext-nvidia-persistenced can start before the module is ready. It then never creates
# /run/nvidia-persistenced and ext-nvidia-cdi-gen retries forever. One restart fixes it.
cdi_finished() { talosctl service ext-nvidia-cdi-gen 2>/dev/null | awk '$1 == "STATE" && $2 == "Finished" {f = 1} END {exit !f}'; }
cdi_settled() {
  local polls="${UP_NODE_TIMEOUT_POLLS:-120}"
  until cdi_finished; do
    polls=$((polls - 1))
    (( polls > 0 )) || return 1
    sleep "${UP_POLL_SECONDS:-5}"
  done
}
if [[ "$want" == true ]] && ! cdi_settled; then
  echo "ext-nvidia-cdi-gen is stuck: restarting ext-nvidia-persistenced"
  talosctl service ext-nvidia-persistenced restart
  cdi_settled || { echo "ext-nvidia-cdi-gen did not finish: check 'talosctl logs ext-nvidia-persistenced'" >&2; exit 1; }
fi

step "5/7 Talos inline manifests"
k8s="$(tofu output -raw kubernetes_version)"
# No grep -q in a pipeline: with pipefail, closing the pipe early kills the writer with
# SIGPIPE and a pending change looked like "in sync". awk reads the whole dry-run.
# Runs after the node is Ready: the dry-run needs the API server, and the Flux CRDs for the
# inline Flux objects (the Flux Operator installs them shortly after the bootstrap).
flux_crds() { kubectl get crd kustomizations.kustomize.toolkit.fluxcd.io -o name >/dev/null 2>&1; }
poll "Flux CRDs never appeared" flux_crds
if ! dryrun="$(talosctl upgrade-k8s --to "$k8s" --dry-run 2>&1)"; then
  printf '%s\n' "$dryrun" | tail -5 >&2
  echo "talosctl upgrade-k8s --dry-run failed" >&2
  exit 1
fi
if awk '/^ </ && !/unchanged/ {found = 1} END {exit !found}' <<<"$dryrun"; then
  talosctl upgrade-k8s --to "$k8s"
else
  echo "in sync"
fi

step "6/7 host DNS"
"$SCRIPTS/dns-host.sh" setup

step "7/7 idempotency"
rc=0
tofu plan -input=false -detailed-exitcode "$@" >/dev/null || rc=$?
if [[ $rc -ne 0 ]]; then
  echo "not idempotent: 'tofu plan' after apply exited $rc (2 = pending changes); run 'mise run tofu:plan'" >&2
  exit 1
fi
echo "plan is empty"
printf '\n[up] done: mise exec -- kubectl get nodes; mise exec -- flux get kustomizations\n'
