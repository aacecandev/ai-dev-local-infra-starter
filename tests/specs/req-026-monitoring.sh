#!/usr/bin/env bash
# REQ-026 / T-070, T-071 — Spec: specs/requirements.md#REQ-026
# Monitoring platform (kube-prometheus-stack) and inference API metrics.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/platform-config)"
hr="$(doc HelmRelease kube-prometheus-stack)"

# --- criterion 1: the stack -----------------------------------------------------------------
has "$(doc Namespace monitoring)" "pod-security.kubernetes.io/enforce: privileged" "namespace monitoring is privileged (node-exporter reads the host)"
has "$hr" "version: [0-9]+\.[0-9]+\.[0-9]+$" "chart pinned"
has "$hr" "retention: 7d" "Prometheus keeps 7 days"
has "$hr" "storageClassName: openebs-hostpath" "Prometheus data on openebs-hostpath"
for s in serviceMonitorSelectorNilUsesHelmValues ruleSelectorNilUsesHelmValues podMonitorSelectorNilUsesHelmValues; do
  has "$hr" "$s: false" "Prometheus picks up every $s object"
done
has "$hr" "existingSecret: grafana-admin" "Grafana admin from the grafana-admin Secret"
has "$(doc ExternalSecret grafana-admin)" "key: platform/grafana/admin" "grafana-admin from OpenBao"
has "$(cat kubernetes/platform-config/monitoring/tofu/main.tf)" 'name *= "platform/grafana/admin"' "tofu writes platform/grafana/admin"
has "$hr" "searchNamespace: ALL" "dashboards from ConfigMaps of any namespace"
for c in kubeEtcd kubeScheduler kubeControllerManager kubeProxy; do
  has "$(grep -A1 "^    $c:" <<<"$hr")" "enabled: false" "$c scrape off (Talos does not expose it)"
done
hasnt "$hr" "adminPassword: [^ ]" "no Grafana password in the values"

# --- criterion 2: routes, Homepage, docs ----------------------------------------------------
for h in grafana prometheus; do
  has "$(doc HTTPRoute $h)" "$h.ai.local.test" "HTTPRoute $h.ai.local.test"
  has "$(cat kubernetes/apps/homepage/config/services.yaml)" "href: https://$h.ai.local.test$" "Homepage button for $h"
done
has "$(cat docs/guides/openbao.md)" "platform/grafana/admin" "OpenBao guide lists the Grafana admin"

exit "$fail"
