# Prefect and the Titanic dataset (REQ-011)

Prefect orchestrates the data flows of the platform. The first two load the Titanic dataset into
the RustFS bucket `datasets` and generate synthetic copies of it with
[SDV](https://docs.sdv.dev/) (`GaussianCopulaSynthesizer`).

## Pieces

| Path | What it is |
| --- | --- |
| `kubernetes/apps/prefect/server.yaml` | Prefect server (API + UI), basic auth, database `prefect-db` (CloudNativePG) |
| `kubernetes/apps/prefect/worker.yaml` | Process worker, work pool `local`. Flow runs execute in this pod. An init container installs `flows/requirements.txt` (exported from `flows/uv.lock`, every package hash-pinned, CPU-only torch; about 1.4 GB) into an emptyDir with `pip --require-hashes --no-deps` |
| `kubernetes/apps/prefect/flows/titanic.py` | Flows `titanic-ingest` and `titanic-synthetic` |
| `kubernetes/apps/prefect/flows/register.py` | Run by the Job `prefect-register`: registers both deployments and runs `titanic-ingest` once |
| `kubernetes/apps/prefect/tofu/` | Generates `platform/prefect/db` and `platform/prefect/admin` in OpenBao (REQ-010) |

The worker reads the S3 keys of the RustFS user `prefect` from OpenBao (`platform/rustfs/prefect`)
with hvac on every run: ServiceAccount `prefect-worker`, role and policy `prefect`. No key is in
the pod environment.

## Deployments

| Deployment | When it runs | What it does |
| --- | --- | --- |
| `titanic-ingest/titanic-ingest` | Once after registration; by hand afterwards | Uploads `s3://datasets/titanic/titanic.csv` (891 rows) from a pinned commit of `datasciencedojo/datasets` after checking its SHA-256. If the object already exists it does nothing. Ends with `titanic-load-db` |
| `titanic-synthetic/titanic-synthetic` | Only by hand (no schedule) | Fits a GaussianCopula on `titanic/titanic.csv` and writes `titanic/synthetic/titanic_synthetic_<UTC timestamp>.csv` (`num_rows`, default 891). `seed`: empty draws a random one, so every run gives new rows; set it to reproduce a run. Logs the seed and the SDV quality score; the seed and the flow run id go in the object metadata (`seed`, `run-id`). Ends with `titanic-load-db`. Fails, writing nothing, if the original is missing |
| `titanic-load-db/titanic-load-db` | After ingest and synthetic; by hand | Loads the bucket into `datasets-db` ([datasets-db.md](datasets-db.md)): the original when its content changes, each synthetic object once. A run with nothing new changes nothing |

## Generate synthetic data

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

The RustFS user `jupyter` has the same `datasets-rw` policy, so a notebook reads both files with
the S3 client it already has (see "Notebooks" in [vm-infrastructure.md](vm-infrastructure.md)):

```python
import pandas as pd

real = pd.read_csv(s3.get_object(Bucket="datasets", Key="titanic/titanic.csv")["Body"])
keys = [o["Key"] for o in s3.list_objects_v2(Bucket="datasets", Prefix="titanic/synthetic/")["Contents"]]
synthetic = pd.read_csv(s3.get_object(Bucket="datasets", Key=sorted(keys)[-1])["Body"])
```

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
| `titanic-synthetic` fails with `run the titanic-ingest deployment first` | The original is not in the bucket. Run `titanic-ingest` |
| Flow fails with `permission denied` from OpenBao | The `prefect` policy and role are created only when OpenBao is initialized. On a cluster that existed before REQ-011, re-initialize OpenBao ([openbao.md](openbao.md#re-initialize)) |
