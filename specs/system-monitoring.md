# System Monitoring

Monitoring of the inference API, the served model and data drift (REQ-026, REQ-027).
Stack: `kube-prometheus-stack` in namespace `monitoring` (Prometheus with 7 days retention, Alertmanager, Grafana).

## Signals

| Signal | Source | Threshold | Alert |
|--------|--------|-----------|-------|
| API availability | `up{namespace="serving", service="serving"}` | absent for 5m | `ServingDown` (critical) |
| Champion loaded | `serving_model_loaded` | `== 0` for 5m | `ServingNoChampion` (critical) |
| Error ratio | `serving_requests_total` by status | 5xx ratio > 5 % for 5m | `ServingHighErrorRatio` (warning) |
| Latency | `serving_request_duration_seconds` | none (dashboard only) | — |
| Served version, reloads | `serving_model_info`, `serving_model_reloads_total` | none (dashboard only) | — |
| Predictions | `serving_predictions_total`, `serving_prediction_probability` | none (dashboard only) | — |
| Dropped prediction log rows | `serving_prediction_log_rows_total` | none (dashboard only) | — |
| Dataset drift | `serving.drift` in `datasets-db` (written by the `titanic-drift` Prefect deployment) | last result reports dataset drift | `TitanicDatasetDrift` (Grafana alert) |

## Dashboards

- Grafana `https://grafana.ai.local.test`: inference API dashboard (`kubernetes/apps/serving/dashboard.json`) with the drift panel.
- Prometheus `https://prometheus.ai.local.test`.
- Drift HTML reports: MLflow experiment `titanic-monitoring`.

## Definitions

- Alert rules: `kubernetes/apps/serving/monitoring.yaml` (ServiceMonitor and PrometheusRule), `kubernetes/platform-config/monitoring/drift-alert.yaml` (Grafana alert).
- Grafana admin credentials: OpenBao `platform/grafana/admin`.

## Runbooks

- Champion switch: `docs/experiments/2026-12-05-serving-champion-switch.md`
- Drift: `docs/experiments/2026-12-05-monitoring-drift.md`
