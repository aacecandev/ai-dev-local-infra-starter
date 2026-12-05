# Inference API

HTTP API that predicts Titanic survival with the model version that holds the `champion` alias
in MLflow (REQ-025). Source: `images/serving/app.py`. Deployment and operations:
[docs/guides/serving.md](../guides/serving.md).

| Item | Value |
|------|-------|
| Base URL | `https://serving.ai.local.test` (Gateway, TLS from the local CA: `mise run ca:trust`) |
| In-cluster URL | `http://serving.serving.svc` |
| Authentication | None. The API is reachable only from the host and the cluster network. |
| Content type | `application/json` |
| Interactive docs | `GET /docs` (Swagger UI), `GET /openapi.json` (OpenAPI schema). `GET /` redirects to `/docs`. |
| Model | `titanic-survival@champion`, checked every 60 s (`RELOAD_SECONDS`). A new champion needs no restart. |

## Endpoints

| Method | Path | Purpose |
|--------|------|---------|
| `POST` | `/predict` | Predict survival for 1 to 1000 passengers |
| `GET` | `/model` | Model name, alias, version and MLflow run served now |
| `GET` | `/healthz` | Readiness: 200 only when a champion is loaded |
| `GET` | `/metrics` | Prometheus metrics (not in the OpenAPI schema) |

### `POST /predict`

Request body:

```json
{
  "passengers": [
    {"pclass": 1, "sex": "female", "age": 29, "sib_sp": 0, "parch": 0, "fare": 80, "embarked": "S"},
    {"pclass": 3, "sex": "male", "age": 30, "sib_sp": 0, "parch": 0, "fare": 7.25, "embarked": "S"}
  ]
}
```

| Field | Type | Rule |
|-------|------|------|
| `passengers` | array | 1 to 1000 items |
| `pclass` | integer | `1`, `2` or `3` |
| `sex` | string | `male` or `female`, case-insensitive |
| `age` | number or `null` | 0 to 120; `null` when unknown |
| `sib_sp` | integer | ≥ 0, siblings and spouses aboard |
| `parch` | integer | ≥ 0, parents and children aboard |
| `fare` | number or `null` | ≥ 0; `null` when unknown |
| `embarked` | string or `null` | `C`, `Q` or `S`, case-insensitive; `null` when unknown |

Every field is required; use `null` for an unknown value where the type allows it. The model
fills unknown values as in training: median for `age` and `fare`, most frequent value for `embarked`.

Response `200`:

```json
{
  "model": {"name": "titanic-survival", "version": "1"},
  "predictions": [
    {"survived": true, "probability": 0.977},
    {"survived": false, "probability": 0.107}
  ]
}
```

`predictions` keeps the order of `passengers`. `probability` is the probability of survival;
`survived` is `probability >= 0.5`.

Each passenger and its prediction are also stored in `serving.predictions` in `datasets-db`
for drift detection (REQ-027). That write happens in the background: a database problem drops
rows (counted in `serving_prediction_log_rows_total`) and never fails the request.

### `GET /model`

```json
{"name": "titanic-survival", "alias": "champion", "version": "1", "run_id": "<mlflow run id>"}
```

### `GET /healthz`

```json
{"status": "ok", "version": "1"}
```

## Errors

| Status | When | Body |
|--------|------|------|
| `422` | The body breaks a rule above, for example `"pclass": 4` or an empty `passengers` | FastAPI validation error: `{"detail": [{"loc": [...], "msg": "...", "type": "..."}]}` |
| `503` | No champion loaded yet (start-up, or the alias does not exist) | `{"detail": "no titanic-survival@champion loaded yet"}` |

A failed periodic check of the alias keeps serving the version already loaded.

## Metrics

`GET /metrics`, scraped by Prometheus through a ServiceMonitor (REQ-026):

| Metric | Type | Labels | Meaning |
|--------|------|--------|---------|
| `serving_requests_total` | counter | `route`, `status` | Requests by route and HTTP status |
| `serving_request_duration_seconds` | histogram | `route` | Request latency |
| `serving_model_loaded` | gauge | | `1` when a champion is loaded |
| `serving_model_info` | gauge | `name`, `version` | `1` for the version served |
| `serving_model_reloads_total` | counter | `outcome` | Alias checks that loaded a new version or failed |
| `serving_predictions_total` | counter | `survived` | Predictions by outcome |
| `serving_prediction_probability` | histogram | | Predicted probabilities |
| `serving_prediction_log_rows_total` | counter | `outcome` | Prediction log rows stored or dropped |

Alerts and dashboards: [specs/system-monitoring.md](../../specs/system-monitoring.md).

## Examples

```bash
curl -s https://serving.ai.local.test/model

curl -s https://serving.ai.local.test/predict \
  -H 'Content-Type: application/json' \
  -d '{"passengers":[{"pclass":1,"sex":"female","age":29,"sib_sp":0,"parch":0,"fare":80,"embarked":"S"}]}'
```

```python
import httpx

r = httpx.post(
    "http://serving.serving.svc/predict",
    json={"passengers": [{"pclass": 3, "sex": "male", "age": 30, "sib_sp": 0,
                          "parch": 0, "fare": 7.25, "embarked": "S"}]},
)
r.raise_for_status()
print(r.json()["predictions"][0])
```
