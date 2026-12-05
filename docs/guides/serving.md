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

## First image on a new cluster

`mlops/titanic` is created as a copy of this repository, so no push reaches Gitea and the release
pipeline never runs by itself. The Job `serving-image-bootstrap` (REQ-030) does it instead:

1. The Kustomization `serving` waits for `harbor` and `gitea-actions`, then applies the Job.
2. If Harbor already has a semver tag of `mlops/serving`, the Job ends.
3. Otherwise, unless a release run is already queued or running, it dispatches `release.yaml` on
   `main` as the Gitea user `release-bot` (write on `mlops/titanic` only). With no tag yet the run
   releases `v1.0.0` and builds every image. A dispatch with no release due rebuilds the images
   of the highest existing tag, without a new tag, so a failed build can be retried.
4. It polls Harbor until the tag appears, then the provider exports it and the Deployment rolls
   out. After 3 runs with no tag, or 30 minutes, the Job fails.

```bash
kubectl -n serving logs job/serving-image-bootstrap
kubectl -n flux-system get ks serving
```

To run it again (for example after fixing a failed build), delete it and let Flux recreate it:
`kubectl -n serving delete job serving-image-bootstrap`.

## Test a champion change and measure the time

The API checks the alias every `RELOAD_SECONDS` (60 by default), so a new champion should be
served within that period plus the model load (a few seconds), by the same pod. The host must
trust the local CA (`mise run ca:trust`); otherwise add `--cacert` with `.secrets/ca.crt` to every
`curl`.

1. What is served now:

   ```bash
   curl -s https://serving.ai.local.test/model
   # {"name":"titanic-survival","alias":"champion","version":"1","run_id":"..."}
   kubectl -n serving get pods            # note the pod name and RESTARTS
   ```

2. Get a second version. A manual training registers one; on the same data it is not promoted,
   so the alias stays where it is (REQ-021):

   ```bash
   kubectl -n prefect exec deploy/prefect-worker -- \
     prefect deployment run titanic-train/titanic-train --param trigger=manual
   ```

   Wait until it exists (`https://mlflow.ai.local.test/#/models/titanic-survival`, or):

   ```bash
   ADMIN_PASSWORD="$(kubectl -n mlflow get secret mlflow-admin -o jsonpath='{.data.password}' | base64 -d)"
   curl -s -u "admin:$ADMIN_PASSWORD" \
     'https://mlflow.ai.local.test/api/2.0/mlflow/registered-models/get?name=titanic-survival' \
     | jq -r '.registered_model.latest_versions[].version'
   ```

   (`mise run bao:secrets -- platform/mlflow/admin` shows the same password from OpenBao.)

3. Move the alias and measure until the API serves the new version:

   ```bash
   NEW=2
   start=$(date +%s.%N)
   curl -s -u "admin:$ADMIN_PASSWORD" -X POST -H 'Content-Type: application/json' \
     -d "{\"name\":\"titanic-survival\",\"alias\":\"champion\",\"version\":\"$NEW\"}" \
     https://mlflow.ai.local.test/api/2.0/mlflow/registered-models/alias
   until curl -s https://serving.ai.local.test/model | grep -q "\"version\":\"$NEW\""; do sleep 1; done
   awk -v s="$start" -v e="$(date +%s.%N)" 'BEGIN { printf "served after %.1f s\n", e - s }'
   ```

4. Check that nothing restarted and that predictions come from the new version:

   ```bash
   kubectl -n serving get pods            # same pod, same RESTARTS
   curl -s https://serving.ai.local.test/predict -H 'Content-Type: application/json' \
     -d '{"passengers":[{"pclass":1,"sex":"female","age":29,"sib_sp":0,"parch":0,"fare":80,"embarked":"S"}]}'
   # {"model":{"name":"titanic-survival","version":"2"}, ...}
   ```

5. Put the alias back (repeat step 3 with `NEW=1`), or let the next `titanic-train` decide.

Expected: between 0 and `RELOAD_SECONDS` plus a few seconds, depending on where the 60 s cycle
stands when the alias moves. On 2026-12-05 it took 15 s (v1 → v2) and 43.9 s (v2 → v1)
([report](../experiments/2026-12-05-serving-champion-switch.md)). For quicker checks, lower
`RELOAD_SECONDS` in `kubernetes/apps/serving/resourceset.yaml`; every check is one MLflow API call.

## Test a new image version

1. Make a releasable change under `images/serving/` and commit it as `fix:` or `feat:`.
2. Push it to `main` of `mlops/titanic` (procedure in
   [gitea-actions.md](gitea-actions.md#test-the-release-pipeline)); the pipeline pushes
   `mlops/serving:<version>`.
3. Within 5 minutes the provider exports the new tag and the Deployment rolls out:

   ```bash
   kubectl -n serving get resourcesetinputprovider serving-image -o jsonpath='{.status.exportedInputs}'; echo
   kubectl -n serving rollout status deploy/serving
   kubectl -n serving get deploy serving -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
   ```

   To skip the wait: `kubectl -n serving annotate resourcesetinputprovider serving-image
   reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite`.

## Monitoring

`/metrics` (Prometheus), the reload logs, the stored predictions (`serving.predictions`) and the
drift checks are described in [monitoring.md](monitoring.md) (REQ-026, REQ-027).

## Credentials

| What | Where |
| --- | --- |
| MLflow user `serving` | `platform/mlflow/serving`; no grant: it reads through MLflow's default READ permission and cannot write |
| Harbor robot `cluster-pull` (pull only, project `mlops`) | `platform/harbor/pull-robot`; Secret `harbor-pull` (pods and the tag lookup) |
| datasets-db role `serving` (insert only into `serving.predictions`) | `platform/datasets-db/serving`; Secret `datasets-db-serving` (libpq variables) |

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
| `/healthz` 503 | No champion yet, or MLflow unreachable: `kubectl -n serving logs deploy/serving` (reloads at INFO, REQ-026) |
