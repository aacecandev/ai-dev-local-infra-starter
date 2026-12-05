# Experiment: monitoring the inference API and detecting data drift (2026-12-05)

This report describes the first live run of step 5 (REQ-026, REQ-027) on a freshly built
cluster: what the platform measured, how the drift check answered normal and drifted traffic,
how the alerts behaved, and the four problems found and fixed on the way.

| | |
| --- | --- |
| Cluster | New cluster from branch `feature/REQ-026-monitoring` |
| API | `harbor.ai.local.test/mlops/serving:0.1.0`, then `0.1.1` (metric label fix), champion `titanic-survival` v1 |
| Reference data | `titanic.original` (891 passengers), cleaned as for training |
| Result | No drift on 200 real passengers; 7/7 features drifted on 200 unusual ones; MLflow report; Grafana alert firing then clearing; `ServingDown` firing after 6.5 minutes down |

## What runs

```mermaid
flowchart LR
    client["clients"] -->|POST /predict| api["inference API"]
    api -->|/metrics every 30 s| prom[("Prometheus")]
    api -->|insert, background| pred[("datasets-db<br/>serving.predictions")]
    flow["Prefect titanic-drift<br/>every hour"] --> pred
    flow -->|reference| orig[("titanic.original")]
    flow --> drift[("serving.drift")]
    flow -->|HTML report| mlflow[("MLflow<br/>titanic-monitoring")]
    prom --> grafana["Grafana<br/>dashboard + alerts"]
    drift --> grafana
```

## Timeline

| Step | Started by | Outcome |
| --- | --- | --- |
| Cluster built from the branch | **Manual** | Stuck: `platform-config` never healthy (problem 1, then 2) |
| Fixes pushed, Flux reconciled | **Manual** push | Every layer Ready |
| Push to `main` of `mlops/titanic` | **Manual** | Pipeline released `serving:0.1.0`; Flux deployed it |
| 80 predictions (4 passengers × 20) | **Manual** | 80 stored; metrics present but by-route panels empty (problem 3) |
| `titanic-drift` on those 80 | **Manual** run | Drift on 5 features: the traffic, not the flow (problem 4) |
| 200 passengers sampled from `titanic.original` + drift run | **Manual** | `dataset_drift` false, 0/7 features, every p-value > 0.05 |
| 200 drifted passengers (women, first class, 72, fare 260, Cherbourg) + drift run | **Manual** | `dataset_drift` true, 7/7 features; MLflow run with `drift-report.html` (3.9 MB); alert `TitanicDatasetDrift` firing |
| Drifted rows deleted + drift run | **Manual** | `dataset_drift` false; alert inactive at 09:35:39 |
| API scaled to 0 at 09:35:50 | **Manual** | `ServingDown` pending at 09:37:11, firing at 09:42:15; scaled back |
| `fix:` pushed to `mlops/titanic` | **Manual** push | `serving:0.1.1`; p95 of `/predict` 36 ms, 0.345 requests/s by route |

Per-feature result of the normal run (p-values; drift below 0.05):

| Feature | Test | p-value |
| --- | --- | --- |
| age | K-S | 0.1328 |
| fare | K-S | 0.9295 |
| sib_sp | chi-square | 1.0000 |
| parch | chi-square | 0.9741 |
| pclass | chi-square | 0.2186 |
| sex | Z-test | 0.5477 |
| embarked | chi-square | 0.6017 |

## Problems found and fixed

1. **Layer deadlock (Grafana).** Grafana read the `reader` credentials at start; they are made by
   the datasets-db tofu module in the apps layer, which waits for `platform-config`. Grafana never
   started, so `platform-config` never got healthy. Fix: the datasource is a Secret rendered by
   External Secrets and loaded by Grafana's sidecar when it appears.
2. **The same deadlock one level up.** That ExternalSecret stayed not ready in `platform-config`
   (layers use `wait: true`). Fix: it moved to the apps layer
   (`kubernetes/apps/datasets-db/grafana-datasource.yaml`), with the module that creates the
   credentials. Also fixed then: Prometheus could not create its volume subPath on
   openebs-hostpath (`disableMountSubPath: true`).
3. **Metric label clash.** Prometheus Operator puts a label `endpoint` (the port) on every target,
   so the API's `endpoint` label became `exported_endpoint` and the by-route queries returned
   nothing. Fix: the label is `route`; a test rejects every label Prometheus sets on targets.
4. **Unrealistic "normal" traffic.** Four passengers repeated 20 times are not distributed like the
   training data, and Evidently said so. Fix in the guide: normal traffic is sampled from
   `titanic.original`.

Rules learned: a `platform-config` object must never wait for something the apps layer creates;
an exported metric must not use a label Prometheus reserves for targets; a drift test needs
traffic distributed like the reference, not a few repeated rows.

## Manual versus automatic

| Automatic | Manual (for this test) |
| --- | --- |
| Metrics scraping, dashboards, alert evaluation | Building the cluster, pushing the fixes and the branch |
| Storing every prediction | Sending the traffic |
| The drift check every hour, its MLflow report and result row | Running the drift check right away instead of waiting for the hour |
| Image release and deployment of `0.1.1` | Scaling the API down and up to test `ServingDown` |

## Reproduce

[docs/guides/monitoring.md](../guides/monitoring.md), section "Test it end to end".

## Related

- Specs: REQ-026 (monitoring), REQ-027 (prediction log and drift) in `specs/requirements.md`
- Feature log: `specs/features/req26-27-monitoring.md` (L8-L12)
- Earlier reports: [2026-12-05-titanic-champion.md](2026-12-05-titanic-champion.md),
  [2026-12-05-serving-champion-switch.md](2026-12-05-serving-champion-switch.md)
