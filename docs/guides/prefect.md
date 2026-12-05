# Prefect and the Titanic dataset (REQ-011)

Prefect orchestrates the data flows of the platform. The first two load the Titanic dataset into
the RustFS bucket `datasets` and generate synthetic copies of it with
[SDV](https://docs.sdv.dev/) (`TVAESynthesizer`, chosen in [the synthesizer comparison](../experiments/2026-12-05-synthesizers.md)).

## Pieces

| Path | What it is |
| --- | --- |
| `kubernetes/apps/prefect/server.yaml` | Prefect server (API + UI), basic auth, database `prefect-db` (CloudNativePG) |
| `kubernetes/apps/prefect/worker.yaml` | Process worker, work pool `local`. Flow runs execute in this pod. An init container installs `flows/requirements.txt` (exported from `flows/uv.lock`, every package hash-pinned, CPU-only torch; about 1.4 GB) into an emptyDir with `pip --require-hashes --no-deps` |
| `kubernetes/apps/prefect/flows/titanic.py` | Flows `titanic-ingest`, `titanic-synthetic` and `titanic-load-db` |
| `kubernetes/apps/prefect/flows/drift.py` | Flow `titanic-drift` (REQ-027), Evidently data drift of the inference inputs |
| `kubernetes/apps/prefect/flows/train.py` | Flow `titanic-train` (REQ-021); imports `titanic_eda` and `titanic_model` from the shared ConfigMap `titanic-code` (`kubernetes/apps/titanic-code`, mounted at `/opt/titanic`), the same files JupyterLab uses |
| `kubernetes/apps/prefect/flows/register.py` | Run by the Job `prefect-register`: registers both deployments and runs `titanic-ingest` once |
| `kubernetes/apps/prefect/tofu/` | Generates `platform/prefect/db` and `platform/prefect/admin` in OpenBao (REQ-010) |

The worker reads the S3 keys of the RustFS user `prefect` from OpenBao (`platform/rustfs/prefect`)
with hvac on every run: ServiceAccount `prefect-worker`, role and policy `prefect`. No key is in
the pod environment.

## Deployments

| Deployment | When it runs | What it does |
| --- | --- | --- |
| `titanic-ingest/titanic-ingest` | Once after registration; by hand afterwards | Uploads `s3://datasets/titanic/titanic.csv` (891 rows) from a pinned commit of `datasciencedojo/datasets` after checking its SHA-256. If the object already exists it does nothing. Ends with `titanic-load-db` |
| `titanic-synthetic/titanic-synthetic` | Only by hand (no schedule) | Fits TVAE on `titanic/titanic.csv` cleaned as for training (the 7 features and `survived`; REQ-028) and writes `titanic/synthetic/titanic_synthetic_<UTC timestamp>.csv` (`num_rows`, default 891). `seed`: empty draws a random one, so every run gives new rows; set it to reproduce a run. Logs the seed and the SDV quality score; the seed and the flow run id go in the object metadata (`seed`, `run-id`). Ends with `titanic-load-db`. Fails, writing nothing, if the original is missing |
| `titanic-load-db/titanic-load-db` | After ingest and synthetic; by hand | Loads the bucket into `datasets-db` ([datasets-db.md](datasets-db.md)): the original when its content changes, each synthetic object once. A run with nothing new changes nothing. When it loaded new rows (original or synthetic) it rebuilds `titanic.joined` and starts `titanic-train` (REQ-028) |
| `titanic-train/titanic-train` | After a load that brought new rows (original or synthetic); by hand | REQ-021, REQ-028: reads `titanic.joined`, cleans each source with `titanic_eda.clean_joined()`, tests on a fixed 20 % of the real passengers and trains on everything else (`titanic_model.split_joined()`), registers a new version of `titanic-survival` in MLflow as the user `prefect` (experiment `titanic-training`; parameters `synthetic_rows`, `test_sha256`). It gets the alias `champion` when there is none, when the real test set changed, or when its ROC AUC on the real test set is higher ([mlflow.md](mlflow.md#models-and-the-champion-alias)) |
| `titanic-drift/titanic-drift` | Every hour (cron `0 * * * *`); by hand | REQ-027: compares the inputs of the last 24 h stored by the inference API (`serving.predictions`) with `titanic.original` using Evidently; records the result in `serving.drift` and the HTML report in MLflow (experiment `titanic-monitoring`); fewer than 50 rows: recorded as `skipped` ([monitoring.md](monitoring.md#data-drift)) |

## Generate synthetic data

From the host (REQ-028): `mise run titanic:synthetic` (891 rows, random seed), or
`mise run titanic:synthetic -- <rows> [seed]`. It starts `titanic-synthetic` in the cluster; the
run loads the rows into datasets-db, rebuilds `titanic.joined` and starts `titanic-train`, which
registers a new version and promotes it only if it predicts the real test passengers better.

UI: open `https://prefect.ai.local.test` and log in with `bao kv get secret/platform/prefect/admin`
(see [openbao.md](openbao.md#credentials-per-url)). Then go to **Deployments**,
`titanic-synthetic`, **Run**, and **Quick run** (or **Custom run** to change `num_rows` or set `seed`).

CLI, from the worker pod (already authenticated against the server):

```bash
mise exec -- kubectl -n prefect exec deploy/prefect-worker -- \
  prefect deployment run titanic-synthetic/titanic-synthetic --param num_rows=2000 --param seed=42
```

### Reproduce a run

Every `titanic-synthetic` run logs its seed, for example
`Wrote s3://datasets/titanic/synthetic/titanic_synthetic_20261204T172751123456Z.csv (seed 463246438, SDV quality score 0.703)`.
Run it again with `--param seed=463246438` (and the same `num_rows`) to get the same rows. Without
`seed`, a new random one is drawn and the rows differ.

## Read the data from JupyterLab

JupyterLab has no S3 access: `titanic-load-db` copies every object into the database `datasets`,
and notebooks read it there ([datasets-db.md](datasets-db.md#query-from-jupyterlab)). The
Titanic notebook (`~/titanic/titanic.ipynb`) does it for you.

## Change a flow

Edit `flows/titanic.py`, run its tests, and push:

```bash
bash tests/specs/req-011-prefect.sh
```

Flux updates the ConfigMap `prefect-flows`, and the next run reads the new code. The Job
`prefect-register` mounts a hash-suffixed copy, so Flux recreates it and the deployments are
registered again with the new parameters.

To change a dependency, edit `flows/pyproject.toml` and regenerate the lock and the exported
requirements (in `kubernetes/apps/prefect/flows`):

```bash
uv lock && uv export --frozen --no-dev --no-emit-project -o requirements.txt
```

After the push, restart the worker so the init container installs the new pins
(`kubectl -n prefect rollout restart deploy/prefect-worker`).

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| Worker pod stuck in `Init` for minutes | The init container installs SDV and torch (about 1.4 GB), and does it again on every pod start. Follow it with `kubectl -n prefect logs deploy/prefect-worker -c install-deps -f` |
| `titanic-load-db` failed after loading, while starting `titanic-train` | The data is in the database, but the next load sees nothing new and will not start training: run `titanic-train/titanic-train` by hand |
| `titanic-synthetic` fails with `run the titanic-ingest deployment first` | The original is not in the bucket. Run `titanic-ingest` |
| Flow fails with `permission denied` from OpenBao | The `prefect` policy and role are created only when OpenBao is initialized. On a cluster that existed before REQ-011, re-initialize OpenBao ([openbao.md](openbao.md#re-initialize)) |
