# Add metrics, dashboards and alerts (REQ-032)

Make Prometheus scrape your application, show it in Grafana and alert on it, the way
`kubernetes/apps/serving/` does for the inference API. Everything is code in Git: Flux applies
it and nothing is clicked together in a UI.

## Prerequisites

- An application running in the cluster ([add-service.md](add-service.md)) that exposes
  Prometheus metrics over HTTP, for example on `/metrics`.
- The monitoring stack (`kubernetes/platform-config/monitoring`, chart kube-prometheus-stack),
  described in [monitoring.md](monitoring.md). It lives in `platform-config` on purpose: every
  application waits for that layer, so the CRDs below exist when your manifests arrive.

How the stack finds your objects (`kubernetes/platform-config/monitoring/helmrelease.yaml`):

| Object | Picked up when |
| --- | --- |
| ServiceMonitor, PodMonitor, PrometheusRule | Any namespace, no label needed (`serviceMonitorSelectorNilUsesHelmValues`, `podMonitorSelectorNilUsesHelmValues` and `ruleSelectorNilUsesHelmValues` are `false`) |
| Grafana dashboard | A ConfigMap labelled `grafana_dashboard: "1"` in any namespace (sidecar, `searchNamespace: ALL`) |
| Grafana alert rule | A ConfigMap labelled `grafana_alert: "1"` in any namespace |

## 1. Scrape the application

Label the Service of your app and select it from a `ServiceMonitor` in the app's own namespace
(`kubernetes/apps/serving/monitoring.yaml`). The endpoint `port` is the **name** of the Service
port:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: myapp
  namespace: myapp
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: myapp     # label on the Service
  endpoints:
    - port: http
      path: /metrics
      interval: 30s
```

For pods without a Service use a `PodMonitor` (`spec.selector.matchLabels` on the pod labels and
`podMetricsEndpoints` with the container port name). Add the file to the `resources:` of
`kubernetes/apps/myapp/kustomization.yaml`.

## 2. Add alert rules

Put a `PrometheusRule` in the same file, as `serving` does:

```yaml
---
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: myapp
  namespace: myapp
spec:
  groups:
    - name: myapp
      rules:
        - alert: MyAppDown
          expr: absent(up{namespace="myapp", service="myapp"} == 1)
          for: 5m
          labels:
            severity: critical
          annotations:
            summary: myapp is not being scraped (down or not deployed).
```

`absent(...)` also fires when the target never existed. Alerts show in Prometheus
(`https://prometheus.ai.local.test`, Alerts) and Alertmanager. No notification receiver is
configured, so nothing is sent anywhere.

## 3. Ship a Grafana dashboard

1. Build the dashboard in Grafana (`https://grafana.ai.local.test`, admin from
   `mise run bao:secrets -- platform/grafana/admin`), open **Share, Export, Export as JSON**
   and save it as `kubernetes/apps/myapp/dashboard.json`. Give it a fixed `uid` and `title`
   (`kubernetes/apps/serving/dashboard.json` uses `titanic-serving`) and leave the panels'
   datasource as `{"type": "prometheus", "uid": "prometheus"}`.
2. Generate the labelled ConfigMap from the file in `kubernetes/apps/myapp/kustomization.yaml`,
   as `serving` does:

```yaml
configMapGenerator:
  - name: myapp-dashboard
    namespace: myapp
    files:
      - dashboard.json
    options:
      disableNameSuffixHash: true
      labels:
        grafana_dashboard: "1"
```

`disableNameSuffixHash` keeps the name stable, so the sidecar updates the dashboard in place.
Edits made in the Grafana UI are not saved to Git: export again and commit.

## 4. Grafana alert rules (optional)

Use a Grafana alert instead of a `PrometheusRule` when the query is not PromQL, for example SQL
on a datasource. `kubernetes/platform-config/monitoring/drift-alert.yaml` is the example: a
ConfigMap labelled `grafana_alert: "1"` whose data is Grafana's alert provisioning file. It
lives in `platform-config` because Flux variable substitution in the apps layer would rewrite
the `${...}` syntax of Grafana's expressions. Copy that file, change `uid`, `title`, the query
and `folder`, and list it in `kubernetes/platform-config/monitoring/kustomization.yaml`.

## 5. Commit and push to your fork

```bash
git add kubernetes
git commit -m "feat(myapp): metrics, dashboard and alerts"
git push origin <your-branch>
```

## Check it

```bash
mise exec -- flux reconcile kustomization flux-system --with-source
mise exec -- flux get kustomizations myapp
kubectl -n myapp get servicemonitor,prometheusrule
kubectl get configmap -A -l grafana_dashboard=1
```

- Prometheus, `https://prometheus.ai.local.test`, **Status, Targets**: a `myapp` target `UP`
  within a minute. **Alerts** lists your rule (`inactive` is fine).
- Grafana: the dashboard appears after the sidecar reloads (a minute). Rates need at least two
  scrapes, so right after a start panels can say "No data".
- No target? The ServiceMonitor `selector` must match the **Service** labels and `port` its
  port **name**: `kubectl -n myapp get svc myapp --show-labels`. More symptoms in the
  troubleshooting table of [monitoring.md](monitoring.md#troubleshooting).
