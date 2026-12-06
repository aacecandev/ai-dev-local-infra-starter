# Add a Prefect flow

A flow is a Python function in `kubernetes/apps/prefect/flows/`. Flux ships the file to the
cluster in a ConfigMap, the worker runs it, and a registration Job creates its deployment (and
schedule). This guide adds a flow `myflow`. For what the existing flows do, the server, the UI
and the CLI, read [prefect.md](prefect.md).

## Prerequisites

- A running cluster with your fork as the Flux source ([getting-started.md](getting-started.md)).
- The `mise` toolchain (`mise exec -- kubectl`, `uv`).
- Prefect UI login: `bao kv get secret/platform/prefect/admin` ([openbao.md](openbao.md#credentials-per-url)).

## How a flow gets to the cluster

| Piece | Path | Role |
| --- | --- | --- |
| Flow code | `kubernetes/apps/prefect/flows/*.py` | Listed in `kustomization.yaml`; becomes the ConfigMaps `prefect-flows` (no hash, mounted at `/opt/flows` in the worker, read at each run) and `prefect-flows-register` (hash-suffixed, mounted by the Job) |
| Dependencies | `flows/pyproject.toml`, `flows/uv.lock`, `flows/requirements.txt` | The worker init container `install-deps` installs `requirements.txt` with `--require-hashes --no-deps` |
| Registration | `flows/register.py`, Job `prefect-register` | Calls `flow.from_source(...).deploy(...)` on work pool `local`. Flux recreates the Job when any flow file changes |
| Worker | `kubernetes/apps/prefect/worker.yaml` | Process worker; flow runs execute in its pod |

## Steps

1. Create `kubernetes/apps/prefect/flows/myflow.py`. Follow `titanic.py`: import heavy packages
   inside functions, so that registering needs only Prefect.

   ```python
   """myflow: what it does, in one line."""

   from __future__ import annotations

   from prefect import flow, get_run_logger


   @flow(name="myflow")
   def my_flow(name: str = "world") -> str:
       get_run_logger().info("Hello %s", name)
       return name
   ```

2. Add a test next to it (`test_myflow.py`, pytest; see `test_train.py` for the style). The
   script `tests/specs/req-011-prefect.sh` runs every test in `flows/` against `uv.lock`.

3. List the file in both generators of `kubernetes/apps/prefect/kustomization.yaml`
   (`prefect-flows` and `prefect-flows-register`):

   ```yaml
   files:
     - flows/titanic.py
     - flows/myflow.py
   ```

   List every `.py` file the flow imports, too (as `datasets_db.py` is). Test files are not
   listed. The shared `titanic_*` modules come from `/opt/titanic` ([add-jupyter-notebook.md](add-jupyter-notebook.md#share-code-with-a-prefect-flow)).

4. Register the deployment in `kubernetes/apps/prefect/flows/register.py`, next to the others.
   Without `cron` it runs only by hand; with it, the schedule is a cron expression
   (`titanic-drift` uses `0 * * * *`):

   ```python
   flow.from_source(source=SOURCE, entrypoint="myflow.py:my_flow").deploy(
       name="myflow", work_pool_name=POOL
   )
   # scheduled: add cron="0 * * * *"
   ```

5. New Python dependencies: add them to `dependencies` in `flows/pyproject.toml`, then regenerate
   the lock and the exported requirements (in `kubernetes/apps/prefect/flows`):

   ```bash
   uv lock && uv export --frozen --no-dev --no-emit-project -o requirements.txt
   ```

   Skip this step if the flow only uses packages already listed (`boto3`, `hvac`, `psycopg`,
   `mlflow-skinny`, `sdv`, `evidently`, `torch`, `skops`).

6. Run the flow tests, then commit and push to your fork:

   ```bash
   bash tests/specs/req-011-prefect.sh
   git add kubernetes/apps/prefect
   git commit -m "feat(prefect): add myflow"
   git push
   ```

7. After a dependency change only, restart the worker so the init container installs the new pins
   (it takes minutes, the install is about 1.4 GB):

   ```bash
   mise exec -- kubectl -n prefect rollout restart deploy/prefect-worker
   ```

## Secrets a flow can use

The worker has no secrets in its environment. A flow reads them from OpenBao at run time with
`hvac`, as the ServiceAccount `prefect-worker` (role `prefect`). `titanic.py` `s3_client()` is the
pattern: `VAULT_ADDR`, `VAULT_ROLE` and `VAULT_K8S_TOKEN_PATH` are set; the secret path comes from
an env var.

| Env var (in `worker.yaml`) | OpenBao path | Gives |
| --- | --- | --- |
| `S3_CREDENTIALS_PATH` | `platform/rustfs/prefect` | S3 keys of the RustFS user `prefect` (`AWS_ENDPOINT_URL` is set too) |
| `DATASETS_DB_CREDENTIALS_PATH` | `platform/datasets-db/owner` | Owner of `datasets-db`; `datasets_db.connect()` does the login |
| `MLFLOW_CREDENTIALS_PATH` | `platform/mlflow/prefect` | MLflow user `prefect` (`MLFLOW_TRACKING_URI` is set) |

The policy `prefect` reads only the S3 and `datasets-db` secrets by name. A new secret needs a new
path in the policy and a new env var in `worker.yaml` ([create-secret.md](create-secret.md),
[openbao.md](openbao.md)).

## Check it

Flux applies the change, recreates `prefect-register`, and the flow shows up as a deployment:

```bash
mise exec -- flux reconcile kustomization apps --with-source
mise exec -- kubectl -n prefect get job prefect-register
mise exec -- kubectl -n prefect logs job/prefect-register
mise exec -- kubectl -n prefect exec deploy/prefect-worker -- prefect deployment ls
```

Run it by hand and read the result:

```bash
mise exec -- kubectl -n prefect exec deploy/prefect-worker -- \
  prefect deployment run myflow/myflow --param name=me
```

Or in the UI (`https://prefect.ai.local.test`): **Deployments**, `myflow`, **Run**, then **Flow
Runs** for the logs. A scheduled deployment shows its next runs under **Deployments**.

| Symptom | Cause and fix |
| --- | --- |
| `prefect-register` fails with `work pool 'local' not found` | The worker has not started yet (it creates the pool). The Job retries for 10 minutes |
| The deployment is missing | `register.py` was not changed, or the file is not in `kustomization.yaml`, so the `prefect-flows-register` mount lacks it |
| `ModuleNotFoundError` in a run | The package is not in `flows/requirements.txt`, or the worker was not restarted after the change |
| `permission denied` from OpenBao | The secret is not in the `prefect` policy |
