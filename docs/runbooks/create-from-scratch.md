# Runbook: create the environment from scratch

Brings up the whole platform on a clean host: VM, Talos, Cilium, OpenBao, Flux and every
app. Start from a clean state (see [teardown.md](teardown.md)). Run every command from the
repository root.

## 1. Check the host requirements

```bash
systemctl is-active libvirtd
id -nG | grep -w libvirt
curl -sI https://factory.talos.dev | head -1
```

Expected: `active`, a line with `libvirt`, and an HTTP status line. If you are not in the
group: `sudo usermod -aG libvirt "$USER"`, then log out and in again.

You also need `sudo` (host DNS and CA trust) and `systemd-resolved` (host DNS). The host
needs 8 free vCPUs, 24 GiB of free RAM and 100 GiB of disk under `/var/lib/libvirt/images`.

## 2. Install the toolchain

Follow [getting-started.md](../guides/getting-started.md) once per machine. Short version:

```bash
mise trust
mise install
./tests/specs/req-001-toolchain.sh
mise run pre-commit:install
```

Expected: every line of the toolchain test starts with `ok`.

## 3. Optional: reserve the GPU

Skip this step for a cluster without a GPU. See [gpu-passthrough.md](../guides/gpu-passthrough.md).

```bash
mise run gpu:bind
sudo reboot
mise run gpu:status
export TF_VAR_gpu_pci_addresses='["0000:01:00.0","0000:01:00.1"]'
```

Use the PCI addresses that `gpu:status` prints. `ovmf` must be installed (`sudo apt install
ovmf`). Keep the `export` in the same shell as step 4.

## 4. Create everything

```bash
mise run up
```

`up` runs seven steps, each printed as `[up] N/7`:

1. `secrets:init`: new age key, SOPS rules, local CA and OpenBao keys in `.secrets/`.
2. GPU check (only with `TF_VAR_gpu_pci_addresses`).
3. `tofu init` + `tofu apply`: network, pool, Talos image, VM, Talos config, Cilium, OpenBao
   bootstrap, Flux. No confirmation prompt (`-auto-approve`).
4. Waits for the node to be `Ready`.
5. Syncs the Talos inline manifests.
6. `dns:host`: the host resolves `*.ai.local.test` (asks for `sudo`).
7. `tofu plan` must be empty.

Expected last lines: `plan is empty` and `[up] done`. Flux deploys from the `main` branch on
GitHub; to test another branch pass `-- -var flux_ref=refs/heads/<branch>`.

`up` is idempotent: if it fails, fix the cause and run it again.

## 5. Trust the local CA

`up` does not do this step. Without it, the host does not trust the HTTPS certificates of
`*.ai.local.test`.

```bash
mise run ca:trust
mise run ca:status
```

Firefox and Chrome keep their own store: import `.secrets/ca.crt` there by hand (the CA is
name-constrained to `ai.local.test`).

## 6. Wait for Flux

The apps come up after `up` ends. The first run takes several minutes (image pulls, the
serving image build in Gitea Actions and Harbor).

```bash
mise exec -- kubectl get nodes
mise exec -- flux get kustomizations -A
mise exec -- flux get helmreleases -A
```

Expected: the node `Ready`, and every Kustomization and HelmRelease `True`. To find what is
stuck: `mise exec -- flux get kustomizations -A --status-selector ready=false`.

## 7. Check the services

The checks follow the order in which the platform fills itself: secrets first, then data,
then training, then serving and monitoring. Some overlap on purpose: each one shows you a
service and where its credentials live. `curl` works without `--cacert` once step 5 is done.

Every credential is in OpenBao. `mise run bao:secrets -- <query>` prints one from the host,
for example `mise run bao:secrets -- platform/gitea/admin`. Without a query it opens a picker.

### 7.1 Host DNS and start page

```bash
mise run dns:status
curl -s -o /dev/null -w '%{http_code}\n' https://home.ai.local.test
```

Expected: `configured (~ai.local.test on ...)` and `200`. Open `https://home.ai.local.test`:
it has a button for every service below.

### 7.2 OpenBao (secrets)

```bash
mise exec -- kubectl -n openbao exec openbao-0 -- bao status
```

Expected: `Initialized true` and `Sealed false`. Then log in to `https://bao.ai.local.test`
with method Username, user `admin`, and the password from:

```bash
(cd .secrets && sops decrypt --input-type json --output-type binary openbao-admin-password.sops)
```

The app credentials are under `secret/platform/`. Details: [openbao.md](../guides/openbao.md).

### 7.3 Flux UI

Open `https://flux.ai.local.test` (anonymous, read-only). Every Kustomization and HelmRelease
from step 6 is there, with its events.

### 7.4 RustFS: the dataset is in the bucket

```bash
mise exec -- kubectl -n rustfs get tenant rustfs
mise run bao:secrets -- platform/rustfs/admin
```

Expected: STATE `Ready`. Open `https://rustfs.ai.local.test/rustfs/console/` and log in as
`rustfs-admin` with the `secretkey` field. In bucket `datasets` you see
`titanic/titanic.csv` (891 passengers). Bucket `mlflow` holds the model artifacts.

### 7.5 datasets-db: the original dataset is in the database

```bash
mise exec -- kubectl -n datasets exec datasets-db-1 -c postgres -- \
  psql -U postgres -d datasets -tc 'SELECT count(*) FROM titanic.original'
```

Expected: `891`. The `titanic` schema also has `synthetic`, `loads` and `joined`. Details:
[datasets-db.md](../guides/datasets-db.md).

If the count is `0` or the table does not exist, the first ingest has not finished yet: see
7.7.

### 7.6 Gitea: the code repository

```bash
mise run bao:secrets -- platform/gitea/admin
```

Open `https://gitea.ai.local.test` and log in. Expected: organization `mlops` with
repository `titanic` (a copy of this repository). Its Actions tab
(`https://gitea.ai.local.test/mlops/titanic/actions`) shows the `release` workflow. The first
run builds the serving image (7.10). The runner is in namespace `gitea-actions`:

```bash
mise exec -- kubectl -n gitea-actions get pods
```

Details: [gitea-actions.md](../guides/gitea-actions.md).

### 7.7 Prefect: the pipelines

```bash
mise run bao:secrets -- platform/prefect/admin
```

Open `https://prefect.ai.local.test` and log in. Under Deployments you see:

| Deployment | Runs |
| --- | --- |
| `titanic-ingest/titanic-ingest` | once after registration: uploads `titanic.csv` |
| `titanic-load-db/titanic-load-db` | after ingest or synthetic: fills `titanic.original` and `titanic.joined` |
| `titanic-train/titanic-train` | after a load with new rows: trains and registers a model |
| `titanic-synthetic/titanic-synthetic` | only by hand: generates synthetic passengers |
| `titanic-drift/titanic-drift` | every hour (`0 * * * *`): drift report |

Under Flow Runs, `titanic-ingest`, `titanic-load-db` and `titanic-train` show `Completed`.
The worker installs its dependencies on first start and can stay in `Init` for minutes:

```bash
mise exec -- kubectl -n prefect logs deploy/prefect-worker -c install-deps -f
```

#### Generate synthetic data

Each run adds synthetic passengers, then loads them into the database and retrains.

From the UI: Deployments, `titanic-synthetic`, Run. Quick run uses the defaults; Custom run
lets you set `num_rows` and `seed`.

From the command line (rows and seed are optional; the defaults are 891 rows and a random
seed):

```bash
mise run titanic:synthetic -- 2000 42
```

With the Prefect CLI, which is what the task runs:

```bash
mise exec -- kubectl -n prefect exec deploy/prefect-worker -- \
  prefect deployment run titanic-synthetic/titanic-synthetic --param num_rows=2000 --param seed=42
```

Expected: a new file `titanic/synthetic/titanic_synthetic_<UTC timestamp>.csv` in the
`datasets` bucket, then new `titanic-load-db` and `titanic-train` runs. Details:
[prefect.md](../guides/prefect.md).

### 7.8 JupyterLab: the notebook files

```bash
mise run bao:secrets -- platform/jupyter/token
```

Open `https://jupyter.ai.local.test/?token=<token>`. Expected: folder `titanic/` with
`titanic.ipynb`, `titanic_eda.py` and `titanic_model.py`. They are copied only when missing,
so a reused home keeps older copies.

### 7.9 MLflow: the champion model

```bash
mise run bao:secrets -- platform/mlflow/admin
```

Open `https://mlflow.ai.local.test/#/models/titanic-survival`. Expected: at least one version,
and one of them with alias `champion`. The first `titanic-train` run sets it. Experiments:
`titanic-training` (training flow), `titanic` (notebook), `titanic-monitoring` (drift).

From the command line:

```bash
ADMIN_PASSWORD="$(mise exec -- kubectl -n mlflow get secret mlflow-admin -o jsonpath='{.data.password}' | base64 -d)"
curl -s -u "admin:$ADMIN_PASSWORD" \
  'https://mlflow.ai.local.test/api/2.0/mlflow/registered-models/get?name=titanic-survival' \
  | jq '.registered_model.aliases'
```

Expected: an entry with `"alias": "champion"`. Details: [mlflow.md](../guides/mlflow.md).

### 7.10 Harbor: the serving image

```bash
mise run bao:secrets -- platform/harbor/admin
mise exec -- kubectl -n serving logs job/serving-image-bootstrap
```

Open `https://harbor.ai.local.test`. Expected: project `mlops` with repository `serving` and
tag `v1.0.0`. The Job `serving-image-bootstrap` starts the first `release` run in Gitea; the
serving Deployment picks up the image up to 5 minutes after it is pushed.

### 7.11 Serving: a prediction

```bash
curl -s https://serving.ai.local.test/healthz
curl -s https://serving.ai.local.test/model
curl -s https://serving.ai.local.test/predict -H 'Content-Type: application/json' \
  -d '{"passengers": [{"pclass": 1, "sex": "female", "age": 29, "sib_sp": 0, "parch": 0, "fare": 80, "embarked": "S"}]}'
```

Expected: `/healthz` returns 200 (503 means no image or no champion yet), `/model` shows
`"alias":"champion"`, and `/predict` returns `survived` and `probability` for the passenger.
The interactive API docs are at `https://serving.ai.local.test/docs`. Every prediction is
logged:

```bash
mise exec -- kubectl -n datasets exec datasets-db-1 -c postgres -- \
  psql -U postgres -d datasets -tc 'SELECT count(*) FROM serving.predictions'
```

Details: [serving.md](../guides/serving.md).

### 7.12 Monitoring: Prometheus and Grafana

```bash
curl -s 'https://prometheus.ai.local.test/api/v1/query?query=sum(serving_requests_total)' | jq '.data.result[0].value[1]'
mise run bao:secrets -- platform/grafana/admin
```

Expected: a number greater than 0 after 7.11. Prometheus (`https://prometheus.ai.local.test`,
no login) lists the `serving` target under Status, Targets. In Grafana
(`https://grafana.ai.local.test`) open the dashboard **Titanic inference API**.

### 7.13 Drift report

The drift flow runs every hour. It compares the passengers the API saw in the last 24 hours
with `titanic.original`, and records `skipped` while there are fewer than 50 of them. Send 50
real passengers (picked at random from `titanic.original`, so they should not drift), then
start the flow instead of waiting for the hour:

```bash
mise run serving:traffic
mise exec -- kubectl -n prefect exec deploy/prefect-worker -- prefect deployment run titanic-drift/titanic-drift
```

`mise run serving:traffic -- 200` sends 200. Wait until the `titanic-drift` run shows
`Completed` in Prefect, then read the result:

```bash
mise exec -- kubectl -n datasets exec datasets-db-1 -c postgres -- psql -U postgres -d datasets -c \
  'SELECT run_at, status, rows_current, drifted_columns, drift_share, dataset_drift FROM serving.drift ORDER BY id DESC LIMIT 1'
```

Expected: `status ok`, `rows_current` of at least 50, `dataset_drift f`.

See the report in MLflow:

1. Open `https://mlflow.ai.local.test` and log in as `admin` (password from 7.9).
2. Open Experiments, **titanic-monitoring**.
3. Open the newest run (the top row, from `titanic-drift`).
4. Overview shows the metrics `drift_share` and `dataset_drift`.
5. Artifacts has `drift-report.html`: click it to see the Evidently report, with the
   distribution and test result of each of the seven features.

Grafana shows the same result in the **Titanic inference API** dashboard (panels
**Dataset drift (last run)** and **Features in the last run**). The alert
**TitanicDatasetDrift** (Alerting, folder **MLOps**) fires when a run finds dataset drift.
To cause drift on purpose, see "Try it quickly" in the monitoring guide.
Details: [monitoring.md](../guides/monitoring.md).

## 8. After a host reboot

The host DNS setting lives on the libvirt bridge and is lost on reboot. Run `mise run up`
again (or only `mise run dns:host`).
