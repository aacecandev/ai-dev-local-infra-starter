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
has "$hr" "disableMountSubPath: true" "no subPath on the openebs-hostpath volume (kubelet cannot create it)"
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

# --- criterion 3: API metrics and logs ------------------------------------------------------
img=images/serving
has "$(cat $img/app.py)" '@app.get\("/metrics"' "API exposes /metrics"
for m in serving_requests serving_request_duration_seconds serving_model_loaded serving_model_info serving_model_reloads serving_prediction_probability; do
  has "$(cat $img/app.py)" "\"$m\"" "metric $m"
done
has "$(cat $img/app.py)" "_log_to_stderr\(\)" "reloads logged at INFO on stderr"

# --- criterion 4: ServiceMonitor, dashboard, alerts -----------------------------------------
out="$(mise exec -- kubectl kustomize kubernetes/apps)"
sm="$(doc ServiceMonitor serving)"
has "$sm" "path: /metrics" "ServiceMonitor scrapes /metrics"
has "$sm" "app.kubernetes.io/name: serving" "ServiceMonitor selects the serving Service"
has "$(doc ResourceSet serving)" "        labels:\n|app.kubernetes.io/name: serving" "Service labelled for the ServiceMonitor"
rules="$(doc PrometheusRule serving)"
for a in ServingNoChampion ServingHighErrorRatio ServingDown; do
  has "$rules" "alert: $a" "alert $a"
done
has "$rules" "serving_model_loaded" "no-champion alert uses serving_model_loaded"
has "$rules" '> 0.05' "error alert above 5 %"
dash="$(awk 'BEGIN{RS="---"} /\nkind: ConfigMap\n/ && /grafana_dashboard: "1"/ && /namespace: serving/' <<<"$out")"
has "$dash" "serving_model_info" "dashboard shows the champion version"
has "$dash" "serving_prediction_probability" "dashboard shows predicted probabilities"
hasnt "$dash" "endpoint" "dashboard uses route, not the target label endpoint"

exit "$fail"
