#!/usr/bin/env bash
# REQ-007 / T-022 — Spec: specs/requirements.md#REQ-007, specs/design.md (infra-gpu)
# The infra-gpu layer installs the NVIDIA device plugin with time slicing on the Talos runtime.
# shellcheck disable=SC2016,SC2034,SC2329 # checks are single-quoted strings run by eval in t()
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
t() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
out="$(mise exec -- kubectl kustomize kubernetes/infra-gpu 2>&1)" && rc=0 || rc=$?
doc() { awk -v k="kind: $1" -v n="name: $2" 'BEGIN{RS="---"} index($0, k) && index($0, n) {print}' <<<"$out"; }

t "kubernetes/infra-gpu builds"                  '[[ $rc == 0 ]]'
t "RuntimeClass nvidia uses the Talos nvidia handler" 'doc RuntimeClass nvidia | grep -q "^handler: nvidia$"'
t "namespace allows the privileged device plugin" 'doc Namespace nvidia-device-plugin | grep -q "pod-security.kubernetes.io/enforce: privileged"'
t "time slicing replicas come from GPU_REPLICAS"  'doc ConfigMap device-plugin-config | grep -q "replicas: \${GPU_REPLICAS}"'
t "time slicing shares nvidia.com/gpu"            'doc ConfigMap device-plugin-config | grep -q "name: nvidia.com/gpu"'
t "chart from the NVIDIA Helm repository"         'doc HelmRepository nvidia-device-plugin | grep -q "url: https://nvidia.github.io/k8s-device-plugin"'
t "chart version pinned"                          'doc HelmRelease nvidia-device-plugin | grep -qE "version: [0-9]+\.[0-9]+\.[0-9]+$"'
t "plugin runs with the nvidia RuntimeClass"      'doc HelmRelease nvidia-device-plugin | grep -q "runtimeClassName: nvidia"'
t "plugin reads the time slicing ConfigMap"       'doc HelmRelease nvidia-device-plugin | grep -q "name: device-plugin-config"'
# The config-manager sidecar only reloads on node label changes: the pod template must change
# with GPU_REPLICAS so a new gpu_time_slices restarts the plugin.
t "plugin pods restart when GPU_REPLICAS changes" 'doc HelmRelease nvidia-device-plugin | grep -q "gpu-time-slices: replicas-\${GPU_REPLICAS}$"'
exit $fail
