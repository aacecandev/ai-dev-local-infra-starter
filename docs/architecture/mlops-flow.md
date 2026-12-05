# MLOps flow

How the Titanic survival model moves from raw data to a served, monitored prediction. Every step
runs in the cluster; component placement: [components.md](components.md).

## Diagram

```mermaid
flowchart LR
  subgraph data["Data (REQ-011, REQ-012, REQ-028)"]
    src[("Pinned Titanic CSV<br/>datasciencedojo/datasets")]
    ingest["titanic-ingest<br/>once after registration"]
    synth["titanic-synthetic<br/>by hand: TVAE"]
    s3[("RustFS s3://datasets<br/>titanic/titanic.csv<br/>synthetic batches")]
    load["titanic-load-db"]
    db[("datasets-db<br/>titanic.original<br/>titanic.joined")]
  end

  subgraph train["Training (REQ-021, REQ-028)"]
    trainflow["titanic-train<br/>train on joined minus test rows<br/>evaluate on fixed real test set"]
    registry[("MLflow registry<br/>titanic-survival vN")]
    promote{"ROC AUC higher<br/>or no champion?"}
    champion["alias @champion"]
  end

  subgraph explore["Exploration (REQ-013)"]
    nb["JupyterLab notebook<br/>same modules (titanic-code)"]
  end

  subgraph release["Release (REQ-023, REQ-024)"]
    code["Gitea mlops/titanic<br/>push to main"]
    ci["Gitea Actions<br/>semver tag, Kaniko build"]
    harbor[("Harbor<br/>mlops/serving:X.Y.Z")]
    rsip["ResourceSetInputProvider<br/>every 5 min"]
  end

  subgraph serve["Serving (REQ-025)"]
    api["Inference API<br/>POST /predict"]
    clients(["Clients"])
  end

  subgraph monitor["Monitoring (REQ-026, REQ-027)"]
    preds[("serving.predictions")]
    drift["titanic-drift<br/>hourly, Evidently"]
    driftres[("serving.drift<br/>HTML report in MLflow")]
    prom["Prometheus + Grafana<br/>alerts"]
  end

  src --> ingest --> s3
  s3 --> synth --> s3
  ingest --> load
  synth --> load
  s3 --> load --> db
  load -->|"data changed"| trainflow
  db --> trainflow --> registry --> promote
  promote -->|yes| champion
  promote -->|no| registry
  db --> nb --> registry

  code --> ci --> harbor --> rsip --> api
  champion -->|"alias checked every 60 s"| api
  clients --> api
  api -->|"background insert"| preds
  api -->|"/metrics"| prom
  preds --> drift
  db -->|"reference: titanic.original"| drift
  drift --> driftres --> prom
```

## Steps

| # | Step | Trigger | Output | Requirement |
|---|------|---------|--------|-------------|
| 1 | `titanic-ingest` downloads the pinned CSV (SHA-256 checked) | Once after the flows are registered; by hand | `s3://datasets/titanic/titanic.csv` (891 rows) | REQ-011 |
| 2 | `titanic-synthetic` fits TVAE on the cleaned features and samples rows | By hand: `mise run titanic:synthetic [rows] [seed]` | Synthetic batch in `s3://datasets` | REQ-028 |
| 3 | `titanic-load-db` loads the bucket into PostgreSQL and rebuilds `titanic.joined` | After steps 1 and 2; by hand | `titanic.original`, `titanic.joined` | REQ-012, REQ-028 |
| 4 | `titanic-train` trains on `joined` minus a fixed 20 % of real passengers, evaluates on those | Started by step 3 when the data changed; by hand | New version of `titanic-survival` in MLflow | REQ-021, REQ-028 |
| 5 | Promotion: the new version gets `@champion` when there is none, when the real test set changed, or when its ROC AUC is strictly higher | End of step 4 | Alias `champion` | REQ-021, REQ-028 |
| 6 | A releasable commit (`fix:`, `feat:`) to `mlops/titanic` builds the API image | Push to `main` in Gitea | `harbor.ai.local.test/mlops/serving:X.Y.Z` | REQ-023, REQ-024 |
| 7 | Flux deploys the highest semver tag, pinned by digest | Within 5 minutes of step 6 | Deployment `serving` | REQ-025 |
| 8 | The API serves `@champion` and follows the alias | Alias checked every 60 s; no restart | Predictions | REQ-025 |
| 9 | Each prediction is stored for monitoring | Every `POST /predict`, in the background | `serving.predictions` | REQ-027 |
| 10 | `titanic-drift` compares recent predictions with `titanic.original` | Hourly | `serving.drift`, HTML report in MLflow, alert `TitanicDatasetDrift` | REQ-027 |
| 11 | Prometheus scrapes the API; Grafana shows API, model and drift | Continuous | Alerts `ServingDown`, `ServingNoChampion`, `ServingHighErrorRatio` | REQ-026 |

## Two independent paths to production

- **New model**: steps 1 to 5. Only the MLflow alias moves; the API picks it up without a new
  image or deployment.
- **New API code**: steps 6 and 7. A new image rolls out; it serves whichever version holds
  `@champion`.

The notebook (REQ-013) uses the same cleaning and model modules as the flows
(`kubernetes/apps/titanic-code`), so a model trained by hand there scores like one from
`titanic-train`. It registers versions but never moves the alias.

Measured results of each step: [specs/performance-benchmarks.md](../../specs/performance-benchmarks.md)
and [docs/experiments/](../experiments/).
