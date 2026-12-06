#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2329  # assertions are single-quoted on purpose and evaluated by t()
# REQ-001 / T-007 — Spec: specs/requirements.md#REQ-001 (single command, no manual steps)
# Runs up.sh/down.sh with fake tofu/talosctl/kubectl and helper scripts: touches nothing real.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
repo="$PWD"

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/scripts"
fake() { printf '#!/usr/bin/env bash\necho "%s $*" >> "$LOG"\n%s\n' "$1" "${2:-}" > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
fake tofu 'case "$1" in
  plan) exit "${PLAN_EXIT:-0}" ;;
  output) [[ -n "${OUTPUT_FAIL:-}" ]] && { echo "Error acquiring the state lock" >&2; exit 1; }
    if [[ $* == *-json* ]]; then [[ -n "${STATE_GPU:-}" ]] && echo "{\"gpu_enabled\":{\"value\":$STATE_GPU}}" || echo "{}"
    elif [[ $* == *gpu_enabled* ]]; then [[ -n "${STATE_GPU:-}" ]] || exit 1; echo "$STATE_GPU"
    else echo 1.37.3; fi ;;
esac'
fake talosctl '[[ $1 == service && $2 == ext-nvidia-persistenced && $3 == restart && -n "${CDI_FIXED_BY_RESTART:-}" ]] && echo Finished > "$LOG.cdi"
[[ $1 == service && $2 == ext-nvidia-cdi-gen ]] && { echo "STATE    $(cat "$LOG.cdi" 2>/dev/null || echo "${CDI_STATE:-Finished}")"; exit 0; }
[[ " $* " == *" --dry-run "* && -n "${DRYRUN_FAIL:-}" ]] && { echo "rpc error: unavailable" >&2; exit 1; }
[[ " $* " == *" --dry-run "* ]] && { printf " < %s\n" "${DRYRUN:-unchanged Service/x}"; for _ in $(seq "${DRYRUN_TAIL:-0}"); do echo " < unchanged ConfigMap/kube-system/x"; done; }; exit 0'
fake kubectl 'if [[ $1 == get && $2 == crd ]]; then
  n=$(( $(cat "$LOG.kcrd" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$LOG.kcrd"
  (( n > ${CRD_MISSING_POLLS:-0} )) || exit 1
elif [[ $1 == get ]]; then
  n=$(( $(cat "$LOG.kget" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$LOG.kget"
  (( n > ${KUBE_DOWN_POLLS:-0} )) || { echo "connection refused" >&2; exit 1; }
  echo node/ai-dev-node
fi'
for s in secrets-init dns-host gpu-vfio; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$LOG"\n[[ "%s" == gpu-vfio ]] && printf "%%s\\n" "${GPU_STATUS:-}"\nexit 0\n' "$s" "$s" > "$tmp/scripts/$s.sh"
  chmod +x "$tmp/scripts/$s.sh"
done
export UP_POLL_SECONDS=0 LOG="$tmp/log" PATH="$tmp/bin:$PATH" UP_SCRIPTS_DIR="$tmp/scripts" UP_IAC_DIR="$tmp"
run() { : > "$LOG"; rm -f "$LOG.kget" "$LOG.kcrd" "$LOG.cdi"; (cd "$tmp" && "$repo/scripts/$1" "${@:2}") > "$tmp/out" 2>&1; }
fail=0
t() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
order() { grep -oE '^(secrets-init|gpu-vfio|tofu init|tofu apply|talosctl upgrade-k8s|kubectl wait|dns-host setup|tofu plan)' "$LOG" | tr '\n' ',' ; }

unset TF_VAR_gpu_pci_addresses
run up.sh && rc=0 || rc=$?
t "up succeeds"                         '[[ $rc == 0 ]]'
t "up runs the steps in order"          '[[ $(order) == "secrets-init,tofu init,tofu apply,kubectl wait,talosctl upgrade-k8s,dns-host setup,tofu plan," ]]'
# A fresh checkout (or a teardown that deleted iac/.terraform) has no providers: tofu output
# fails until tofu init runs, so init must come before the GPU-mode state check.
t "tofu init runs before the first tofu output" '[[ $(grep -nE "^tofu (init|output)" "$LOG" | head -1) == *"tofu init"* ]]'
t "apply needs no confirmation"         'grep -q "^tofu apply.*-auto-approve" "$LOG"'
t "no GPU check without GPU"            '! grep -q "^gpu-vfio" "$LOG"'
t "manifest sync skipped when unchanged" '[[ $(grep -c "^talosctl upgrade-k8s" "$LOG") == 1 ]]'

KUBE_DOWN_POLLS=3 run up.sh && rc=0 || rc=$?
t "up waits for the API and the node to register before kubectl wait" '[[ $rc == 0 ]] && [[ $(grep -c "^kubectl get nodes" "$LOG") == 4 ]] && grep -q "^kubectl wait" "$LOG"'
KUBE_DOWN_POLLS=1000 UP_NODE_TIMEOUT_POLLS=5 run up.sh && rc=0 || rc=$?
t "up gives up when the node never registers" '[[ $rc != 0 ]] && ! grep -q "^kubectl wait" "$LOG" && grep -q "never registered" "$tmp/out"'

DRYRUN="configured FluxInstance/flux-system/flux" run up.sh || true
t "manifest sync runs when Talos reports changes" '[[ $(grep -c "^talosctl upgrade-k8s" "$LOG") == 2 ]] && grep -q "^talosctl upgrade-k8s --to 1.37.3$" "$LOG"'

# Real dry-runs print hundreds of lines after the first change: grep -q stops reading early and,
# under pipefail, the SIGPIPE of the writer must not turn a change into "in sync".
DRYRUN="configured FluxInstance/flux-system/flux" DRYRUN_TAIL=20000 run up.sh || true
t "manifest sync runs when the change is followed by a long dry-run" '[[ $(grep -c "^talosctl upgrade-k8s" "$LOG") == 2 ]]'

CRD_MISSING_POLLS=3 run up.sh && rc=0 || rc=$?
t "up waits for the Flux CRDs before the manifest dry-run" '[[ $rc == 0 ]] && [[ $(grep -c "^kubectl get crd" "$LOG") == 4 ]] && [[ $(grep -n "^kubectl get crd" "$LOG" | tail -1 | cut -d: -f1) -lt $(grep -n "^talosctl upgrade-k8s" "$LOG" | head -1 | cut -d: -f1) ]]'

DRYRUN_FAIL=1 run up.sh && rc=0 || rc=$?
t "failing dry-run stops up with a message" '[[ $rc != 0 ]] && grep -q "talosctl upgrade-k8s --dry-run failed" "$tmp/out" && grep -q "rpc error" "$tmp/out"'

PLAN_EXIT=2 run up.sh && rc=0 || rc=$?
t "non-empty plan after apply fails up"  '[[ $rc != 0 ]] && grep -q "not idempotent" "$tmp/out"'

export TF_VAR_gpu_pci_addresses='["0000:01:00.0"]'
GPU_STATUS=$'01:00.0 VGA\n\tKernel driver in use: nvidia' run up.sh && rc=0 || rc=$?
t "GPU not on vfio-pci stops up before tofu" '[[ $rc != 0 ]] && ! grep -q "^tofu apply" "$LOG" && grep -q "gpu:bind" "$tmp/out"'
VFIO=$'01:00.0 VGA\n\tKernel driver in use: vfio-pci\n01:00.1 Audio\n\tKernel driver in use: vfio-pci'
export TF_VAR_ovmf_dir="$tmp/no-ovmf"
GPU_STATUS="$VFIO" run up.sh && rc=0 || rc=$?
t "GPU without OVMF stops up before tofu" '[[ $rc != 0 ]] && ! grep -q "^tofu apply" "$LOG" && grep -q "ovmf" "$tmp/out"'
mkdir -p "$tmp/ovmf" && touch "$tmp/ovmf/OVMF_CODE_4M.fd" "$tmp/ovmf/OVMF_VARS_4M.fd"
export TF_VAR_ovmf_dir="$tmp/ovmf"
GPU_STATUS="$VFIO" run up.sh && rc=0 || rc=$?
t "GPU on vfio-pci lets up continue"     '[[ $rc == 0 ]] && grep -q "^tofu apply" "$LOG"'
unset TF_VAR_ovmf_dir
unset TF_VAR_gpu_pci_addresses

# Switching GPU mode changes the Talos image: OpenTofu would delete the base image the running
# VM disk is backed by. up must refuse before tofu apply.
STATE_GPU=true run up.sh && rc=0 || rc=$?
t "up refuses to drop the GPU from an existing cluster" '[[ $rc != 0 ]] && ! grep -q "^tofu apply" "$LOG" && grep -q "mise run down" "$tmp/out"'
export TF_VAR_gpu_pci_addresses='["0000:01:00.0"]' TF_VAR_ovmf_dir="$tmp/ovmf"
STATE_GPU=false GPU_STATUS="$VFIO" run up.sh && rc=0 || rc=$?
t "up refuses to add a GPU to an existing cluster" '[[ $rc != 0 ]] && ! grep -q "^tofu apply" "$LOG" && grep -q "mise run down" "$tmp/out"'
STATE_GPU=true GPU_STATUS="$VFIO" run up.sh && rc=0 || rc=$?
t "same GPU mode as the cluster continues"     '[[ $rc == 0 ]] && grep -q "^tofu apply" "$LOG"'
# First boot only: ext-nvidia-persistenced starts before the NVIDIA module finishes loading and
# never creates /run/nvidia-persistenced, so ext-nvidia-cdi-gen retries forever.
STATE_GPU=true CDI_STATE=Waiting CDI_FIXED_BY_RESTART=1 UP_NODE_TIMEOUT_POLLS=3 GPU_STATUS="$VFIO" run up.sh && rc=0 || rc=$?
t "up restarts nvidia-persistenced when cdi-gen is stuck" '[[ $rc == 0 ]] && grep -q "^talosctl service ext-nvidia-persistenced restart" "$LOG"'
STATE_GPU=true CDI_STATE=Finished GPU_STATUS="$VFIO" run up.sh && rc=0 || rc=$?
t "no restart when cdi-gen finished"            '[[ $rc == 0 ]] && ! grep -q "ext-nvidia-persistenced restart" "$LOG"'
STATE_GPU=true CDI_STATE=Waiting UP_NODE_TIMEOUT_POLLS=3 GPU_STATUS="$VFIO" run up.sh && rc=0 || rc=$?
t "up fails when cdi-gen never finishes"        '[[ $rc != 0 ]] && grep -q "ext-nvidia-cdi-gen did not finish" "$tmp/out"'
unset TF_VAR_gpu_pci_addresses TF_VAR_ovmf_dir
run up.sh && rc=0 || rc=$?
t "no NVIDIA service checks without GPU"         '! grep -q "^talosctl service" "$LOG"'
OUTPUT_FAIL=1 run up.sh && rc=0 || rc=$?
t "unreadable OpenTofu state stops up before apply" '[[ $rc != 0 ]] && ! grep -q "^tofu apply" "$LOG" && grep -q "state lock" "$tmp/out"'
STATE_GPU=false run up.sh && rc=0 || rc=$?
t "same non-GPU mode continues"                 '[[ $rc == 0 ]] && grep -q "^tofu apply" "$LOG"'

run down.sh || true
t "down destroys with confirmation"      'grep -q "^tofu destroy" "$LOG" && ! grep -q "^tofu destroy.*-auto-approve" "$LOG"'
run down.sh -auto-approve || true
t "down passes extra args to tofu"       'grep -q "^tofu destroy.*-auto-approve" "$LOG"'
exit $fail
