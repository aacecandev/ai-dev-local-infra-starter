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
| `serving_requests_total{route,status}` | Requests by route and HTTP status (`/metrics` itself excluded) |
| `serving_request_duration_seconds{route}` | Latency histogram |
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

Grafana reads `datasets-db` as role `reader` (datasource **datasets**, delivered as a Secret rendered by External Secrets from `kubernetes/apps/datasets-db/grafana-datasource.yaml` and loaded by Grafana's datasource sidecar; it lives in the apps layer with the module that generates those credentials, so neither Grafana nor `platform-config` waits for them): the **Titanic inference
API** dashboard shows the last result, the drifted share over 7 days, the per-feature table and
the stored predictions per hour. The Grafana alert **TitanicDatasetDrift** (folder MLOps) fires when
the last compared run found dataset drift.

Not enough predictions yet? `mise run serving:traffic` sends 50 real passengers (picked at
random from `titanic.original`, so they do not drift) to `/predict`; `-- <count>` sends more.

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

## Test it end to end

A full run with its numbers and the problems it found: [2026-12-05 report](../experiments/2026-12-05-monitoring-drift.md).

The host must trust the local CA (`mise run ca:trust`); otherwise add `--cacert .secrets/ca.crt`
to every `curl`. Times are for a fresh cluster with a champion already loaded (REQ-025).

1. **Normal traffic**: send 200 real passengers, sampled from the training data itself (a few
   repeated passengers would not look like it: Evidently compares distributions):

   ```bash
   kubectl -n datasets exec datasets-db-1 -c postgres -- psql -U postgres -d datasets -tAc \
     "SELECT json_build_object('pclass',pclass,'sex',sex,'age',age,'sib_sp',sib_sp,'parch',parch,'fare',fare,'embarked',embarked)
      FROM titanic.original ORDER BY random() LIMIT 200" > /tmp/normal.jsonl
   while read -r passenger; do
     curl -s -o /dev/null https://serving.ai.local.test/predict \
       -H 'Content-Type: application/json' -d "{\"passengers\":[$passenger]}"
   done < /tmp/normal.jsonl
   ```

2. **Metrics**: within 30 s Prometheus has them; the dashboard shows requests, latency and the
   champion version:

   ```bash
   curl -s https://serving.ai.local.test/metrics | grep -E '^serving_(model_info|predictions_total|prediction_log_rows_total)'
   curl -s 'https://prometheus.ai.local.test/api/v1/query?query=sum(serving_requests_total)' | jq '.data.result[0].value[1]'
   ```

   Grafana: `https://grafana.ai.local.test`, dashboard **Titanic inference API**
   (admin: `mise run bao:secrets -- platform/grafana/admin`).

   Rates and latency (`rate()`, `histogram_quantile()`) need at least two scrapes of a series:
   on a pod that just started, spread the traffic over a couple of minutes, otherwise those
   panels show "No data" or `NaN` while the counters already show the requests.

3. **Prediction log**: the 200 passengers are in `serving.predictions`:

   ```bash
   kubectl -n datasets exec datasets-db-1 -c postgres -- psql -U postgres -d datasets -tc \
     'SELECT count(*) FROM serving.predictions'
   ```

4. **No drift yet**: run the drift flow now (it also runs every hour) and read its result:

   ```bash
   kubectl -n prefect exec deploy/prefect-worker -- prefect deployment run titanic-drift/titanic-drift
   kubectl -n datasets exec datasets-db-1 -c postgres -- psql -U postgres -d datasets -c \
     'SELECT run_at, status, rows_current, drifted_columns, drift_share, dataset_drift FROM serving.drift ORDER BY id DESC LIMIT 1'
   ```

   Expected: `status ok`, `dataset_drift f`, no drifted feature (on 2026-12-05: every p-value
   above 0.05).

5. **Drift on purpose**: send passengers unlike the training data, as many as the normal ones:

   ```bash
   for _ in $(seq 200); do
     curl -s -o /dev/null https://serving.ai.local.test/predict -H 'Content-Type: application/json' \
       -d '{"passengers":[{"pclass":1,"sex":"female","age":72,"sib_sp":0,"parch":0,"fare":260,"embarked":"C"}]}'
   done
   kubectl -n prefect exec deploy/prefect-worker -- prefect deployment run titanic-drift/titanic-drift
   ```

   Read `serving.drift` again: `dataset_drift t` (on 2026-12-05: all seven features drifted).

6. **Report and alert**:
   - MLflow: `https://mlflow.ai.local.test`, experiment **titanic-monitoring**, the last
     `titanic-drift` run: metrics `drift_share`, `dataset_drift` and the artifact
     `drift-report.html` (per-feature distributions).
   - Grafana: dashboard panels **Dataset drift (last run)** and **Features in the last run**; Alerting,
     folder **MLOps**, rule **TitanicDatasetDrift** firing within 5 minutes (its evaluation
     interval).

7. **Back to normal**: the window is 24 h, so the drift clears a day after the drifted traffic
   stops, or right away by removing those rows:

   ```bash
   kubectl -n datasets exec datasets-db-1 -c postgres -- psql -U postgres -d datasets -c \
     "DELETE FROM serving.predictions WHERE age = 72 AND fare = 260"
   kubectl -n prefect exec deploy/prefect-worker -- prefect deployment run titanic-drift/titanic-drift
   ```

8. **Alerts of the API**: stop it and watch `ServingDown` in Prometheus (Alerts):

   ```bash
   kubectl -n serving scale deploy/serving --replicas=0
   curl -s https://prometheus.ai.local.test/api/v1/alerts | jq '.data.alerts[] | select(.labels.alertname=="ServingDown") | .state'
   kubectl -n serving scale deploy/serving --replicas=1    # afterwards
   ```

   It turns `pending` once Prometheus misses a scrape (about 1.5 minutes on 2026-12-05) and
   `firing` 5 minutes later (6.5 minutes in total).

## Troubleshooting

| Symptom | Check |
| --- | --- |
| No `serving` target in Prometheus | `kubectl -n serving get servicemonitor serving`; the Service needs the label `app.kubernetes.io/name: serving` |
| Dashboard drift panels "No data" | Datasource **datasets** (Grafana, Connections). It arrives as the Secret `grafana-datasource-datasets` once the apps layer created the reader credentials: `kubectl -n monitoring get externalsecret grafana-datasets-reader`. `serving.drift` exists only after the first drift run |
| Prometheus pod `CreateContainerConfigError`, `failed to create subPath directory` | `disableMountSubPath: true` must stay in `prometheusSpec.storageSpec`: openebs-hostpath volumes take no subPath |
| `titanic-drift` always `skipped` | Fewer than 50 predictions in the last 24 h: `mise run serving:traffic` |
| `serving_prediction_log_rows_total{outcome="dropped"}` grows | The API cannot write to datasets-db: `kubectl -n serving logs deploy/serving \| grep 'cannot store'` |
| Alert rule missing in Grafana | `kubectl -n monitoring get configmap titanic-drift-alert`; Grafana logs of the alerts sidecar |

## Try it quickly


```bash
for i in $(seq 20); do
  curl -s https://serving.ai.local.test/predict -H 'Content-Type: application/json' \
    -d '{"passengers":[{"pclass":3,"sex":"male","age":30,"sib_sp":0,"parch":0,"fare":7.25,"embarked":"S"}]}' >/dev/null
done
curl -s https://serving.ai.local.test/metrics | grep -E '^serving_(model_info|predictions_total)'
```

Then open Grafana, dashboard **Titanic inference API**.
