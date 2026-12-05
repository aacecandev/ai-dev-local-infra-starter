# Inference API (REQ-025)

`https://serving.ai.local.test` serves survival predictions from the version of
`titanic-survival` that holds the alias `champion` in MLflow. The training flow (REQ-021) moves
that alias; the API follows it within a minute, without a restart.

```mermaid
flowchart LR
    push["push to main<br/>(Gitea mlops/titanic)"] --> ci["release pipeline<br/>tag vX.Y.Z, Kaniko"]
    ci --> harbor[("Harbor<br/>mlops/serving:X.Y.Z")]
    harbor -->|"tags, every 5 min"| rsip["ResourceSetInputProvider<br/>serving-image"]
    rsip --> rs["ResourceSet serving<br/>Deployment tag@digest"]
    rs --> pod["API pod"]
    mlflow[("MLflow<br/>titanic-survival@champion")] -->|"alias, every 60 s"| pod
```

## Endpoints

| Endpoint | Answer |
| --- | --- |
| `GET /healthz` | 200 with the loaded version; 503 while no champion is loaded (readiness) |
| `GET /model` | Name, alias, version and MLflow run of the loaded champion |
| `POST /predict` | `{"passengers": [...]}` → one `{"survived", "probability"}` per passenger; invalid input 422 |
| `GET /docs` | Interactive OpenAPI page (`/` redirects here) |

```bash
curl -s https://serving.ai.local.test/predict -H 'Content-Type: application/json' -d '{
  "passengers": [{"pclass": 1, "sex": "female", "age": 29, "sib_sp": 0, "parch": 0, "fare": 80, "embarked": "S"}]
}'
```

Fields: `pclass` 1-3, `sex` `male`/`female`, `age` and `fare` (non-negative, may be `null`),
`sib_sp` and `parch` (non-negative integers), `embarked` `C`/`Q`/`S` or `null`. Text is trimmed
and case-normalized like the training cleaning; missing values are imputed by the model pipeline.

## How a new version is deployed

1. A releasable commit (`fix:`, `feat:`) reaches `main` of `mlops/titanic`: the pipeline tags it and
   pushes `harbor.ai.local.test/mlops/serving:<version>` (REQ-024).
2. Within 5 minutes the `ResourceSetInputProvider` `serving-image` sees the higher semver tag and
   exports it with its digest.
3. The `ResourceSet` `serving` renders the Deployment with `<tag>@<digest>`; Kubernetes rolls it out.

Nothing is committed to Git. Check what is running:

```bash
kubectl -n serving get resourcesetinputprovider serving-image -o jsonpath='{.status.exportedInputs}'
kubectl -n serving get deploy serving -o jsonpath='{.spec.template.spec.containers[0].image}'
```

Until the first `serving` image exists the provider exports nothing and there is no Deployment.

## Credentials

| What | Where |
| --- | --- |
| MLflow user `serving` | `platform/mlflow/serving`; no grant: it reads through MLflow's default READ permission and cannot write |
| Harbor robot `cluster-pull` (pull only, project `mlops`) | `platform/harbor/pull-robot`; Secret `harbor-pull` (pods and the tag lookup) |

Nodes trust the local CA through a Talos `TrustedRootsConfig`, so containerd pulls from
`harbor.ai.local.test`.

## Develop

```bash
cd images/serving
uv run pytest -q tests            # trains with titanic_model, registers in a local MLflow
docker build -t serving . && docker run --rm -p 8000:8000 -e MLFLOW_TRACKING_URI=... serving
```

After changing dependencies: `uv lock && uv export --frozen --no-dev --no-emit-project -o requirements.txt`.
Keep `scikit-learn`, `skops` and `mlflow-skinny` at the versions of the training flow.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| No Deployment | `kubectl -n serving describe resourcesetinputprovider serving-image`: no tag yet, or the pull secret / CA is wrong |
| Pod `ImagePullBackOff` with `x509` | The node does not trust the local CA: the Talos `TrustedRootsConfig` is missing (re-apply `iac/`) |
| `/healthz` 503 | No champion yet, or MLflow unreachable: `kubectl -n serving logs deploy/serving` |
