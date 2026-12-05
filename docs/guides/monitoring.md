# Monitoring (REQ-026, REQ-027)

Prometheus collects metrics of the cluster and of the inference API, Grafana shows them, and
Alertmanager holds the alerts. Everything is in namespace `monitoring`
(`kubernetes/platform-config/monitoring`, chart kube-prometheus-stack).

| URL | What | Credentials |
| --- | --- | --- |
| `https://grafana.ai.local.test` | Dashboards: cluster (chart defaults), **Titanic inference API** | `mise run bao:secrets -- platform/grafana/admin` |
| `https://prometheus.ai.local.test` | Queries, targets, alerts (read-only) | None on the local network |

## Inference API metrics

The API exposes `/metrics` (scraped every 30 s by the ServiceMonitor `serving`):

| Metric | Meaning |
| --- | --- |
| `serving_requests_total{endpoint,status}` | Requests by route and HTTP status (`/metrics` itself excluded) |
| `serving_request_duration_seconds{endpoint}` | Latency histogram |
| `serving_model_loaded` | 1 when a champion is loaded, 0 otherwise (`/predict` answers 503) |
| `serving_model_info{name,version}` | The loaded champion (value 1) |
| `serving_model_reloads_total{outcome}` | Alias checks that `loaded` a version or `failed` (no champion, MLflow unreachable, load error) |
| `serving_prediction_probability` | Histogram of predicted survival probabilities |
| `serving_predictions_total{survived}` | Predictions by outcome |
| `serving_prediction_log_rows_total{outcome}` | Predictions `stored` in datasets-db or `dropped` |

Model reloads are logged at INFO (`kubectl -n serving logs deploy/serving | grep 'serving:'`).

## Prediction log

Every passenger sent to `/predict` is stored with its answer in `datasets-db`, table
`serving.predictions` (model version, the seven inputs, probability, outcome). The API writes as
role `serving`, which can only insert, from a background thread: a database problem drops rows
(`serving_prediction_log_rows_total{outcome="dropped"}`) and never fails `/predict`.

```bash
kubectl -n datasets exec datasets-db-1 -c postgres -- psql -U postgres -d datasets -c \
  'SELECT created_at, model_version, sex, pclass, probability FROM serving.predictions ORDER BY id DESC LIMIT 5'
```

## Alerts

| Alert | Fires when (for 5 min) |
| --- | --- |
| `ServingDown` | Prometheus has no `up` sample of the API (down, or no image deployed yet) |
| `ServingNoChampion` | `serving_model_loaded` is 0 |
| `ServingHighErrorRatio` | More than 5 % of requests answer 5xx |

They show in Prometheus (Alerts) and Alertmanager; no notification receiver is configured.

## Data drift

Deployment `titanic-drift` (Prefect, every hour) compares the inputs of the last 24 h in
`serving.predictions` with `titanic.original`, cleaned exactly as for training:

- one Evidently test per feature: K-S for `age` and `fare`, chi-square or Z-test for the others;
  a feature drifts when p < 0.05;
- **dataset drift** when at least half of the seven features drift;
- fewer than 50 rows in the window: the run is recorded as `skipped` and nothing is compared.

Each run adds a row to `serving.drift` (window, rows compared, drifted features, share, dataset
drift, per-feature results, MLflow run). Compared runs log the HTML report (`drift-report.html`)
and their numbers to MLflow, experiment **titanic-monitoring**.

Grafana reads `datasets-db` as role `reader` (datasource **datasets**): the **Titanic inference
API** dashboard shows the last result, the drifted share over 7 days, the per-feature table and
the stored predictions per hour. The Grafana alert **TitanicDatasetDrift** (folder MLOps) fires when
the last compared run found dataset drift.

Run it now instead of waiting for the hour:

```bash
kubectl -n prefect exec deploy/prefect-worker -- prefect deployment run titanic-drift/titanic-drift
kubectl -n datasets exec datasets-db-1 -c postgres -- psql -U postgres -d datasets -c \
  'SELECT run_at, status, rows_current, drifted_columns, drift_share, dataset_drift FROM serving.drift ORDER BY id DESC LIMIT 3'
```

To see it fire, send passengers unlike the training data (for example only first-class women of
70 with high fares) until there are at least 50 in the window, then run the deployment.

## Dashboards and rules from other apps

Prometheus selects ServiceMonitors, PodMonitors and PrometheusRules of every namespace; Grafana
loads every ConfigMap labelled `grafana_dashboard: "1"` in any namespace. An app ships its own
next to its manifests, as `kubernetes/apps/serving` does (`monitoring.yaml`, `dashboard.json`).

## Talos

Talos binds etcd, the scheduler and the controller manager to localhost and the cluster has no
kube-proxy (Cilium), so the chart's scrapes of those are off; their default dashboards stay empty.

## Try it

```bash
for i in $(seq 20); do
  curl -s https://serving.ai.local.test/predict -H 'Content-Type: application/json' \
    -d '{"passengers":[{"pclass":3,"sex":"male","age":30,"sib_sp":0,"parch":0,"fare":7.25,"embarked":"S"}]}' >/dev/null
done
curl -s https://serving.ai.local.test/metrics | grep -E '^serving_(model_info|predictions_total)'
```

Then open Grafana, dashboard **Titanic inference API**.
