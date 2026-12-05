# MLflow (REQ-014)

MLflow tracks training runs (parameters, metrics, artifacts) and keeps the model registry.
The UI and API are at `https://mlflow.ai.local.test`, behind basic auth.

## Pieces

| Path | What it is |
| --- | --- |
| `kubernetes/apps/mlflow/helmrelease.yaml` | Chart `community-charts/mlflow` 1.11.7 (MLflow 3.16.0): basic auth, backend and auth databases on CNPG `mlflow-db` (`mlflow`, `mlflow_auth`), artifacts in the RustFS bucket `mlflow` served by MLflow |
| `kubernetes/apps/mlflow/users/` | Job `mlflow-users` and `ensure_users.py`: create the MLflow users (today `jupyter`) through the API, as the admin |
| `kubernetes/apps/mlflow/tofu/` | Generates `platform/mlflow/{db,admin,jupyter,flask}` in OpenBao (REQ-010) |
| `kubernetes/platform-config/rustfs/` | Bucket `mlflow`, policy `mlflow-rw`, RustFS user `mlflow` (`platform/rustfs/mlflow`) |

## Users

| User | Who | Can | Password |
| --- | --- | --- | --- |
| `admin` | You, in the UI | Everything, including users and permissions | `bao kv get secret/platform/mlflow/admin` |
| `jupyter` | JupyterLab (Titanic notebook) | Create experiments, runs and registered models; manage what it creates; add versions and aliases to `titanic-survival`; read the rest | `secret/platform/mlflow/jupyter`, read with hvac (policy `jupyter`) |
| `prefect` | Prefect worker (`titanic-train`, REQ-021) | Same as `jupyter` | `secret/platform/mlflow/prefect`, read with hvac (policy `prefect`) |

Every authenticated user can read every experiment and model (`defaultPermission: READ`);
writing needs ownership (a user owns what it creates) or a grant from the admin. Requests without
credentials get 401. To add a user (for example `prefect` in the next step), generate its entry
in `kubernetes/apps/mlflow/tofu/main.tf`, add an ExternalSecret and its variables to the Job, and
list it in `MLFLOW_USERS`.

Clients never touch the bucket: MLflow stores and serves the artifacts itself
(`--serve-artifacts`), so JupyterLab keeps no S3 access (REQ-004).

## Models and the champion alias

The Job `mlflow-users` also creates the registered model `titanic-survival` and gives `jupyter`
and `prefect` EDIT on it (MLflow 3.16 permissions API), so both can add versions and set aliases
whoever registered first. The notebook adds versions by hand; `titanic-train` (REQ-021, REQ-028)
trains on `titanic.joined` (original plus synthetic rows), tests on a fixed 20 % of the **real**
passengers, adds a version after each training and moves the alias **`champion`** to it when
there is no champion, when the real test set changed (the original data changed: the champion's
run has another `test_sha256`, so scores are not comparable), or when its ROC AUC on the same real
test set is higher. Synthetic rows alone never promote a version that is not better. The flow
never loads the champion's model to compare (a version registered by another client could carry
an unsafe serialization format); it reads the metric and the test fingerprint the champion's run
recorded. Deleting an
alias needs more than EDIT: do it as `admin`. Serving (next step) loads
`models:/titanic-survival@champion`. To pin a version by hand, set the alias in the UI (model page
> version > **Aliases**) as `admin`, `jupyter` or `prefect`.

The first run of the whole pipeline, step by step, is in
[experiments/2026-12-05-titanic-champion.md](../experiments/2026-12-05-titanic-champion.md).

## Use it from JupyterLab

The pod has `MLFLOW_TRACKING_URI` and `MLFLOW_CREDENTIALS_PATH`. The Titanic notebook
(`~/titanic/titanic.ipynb`, section 7) reads the password from OpenBao, sets it only in the
kernel and calls `titanic_model.log_to_mlflow()`, which logs parameters and metrics, stores the
fitted pipeline and registers a new version of `titanic-survival`:

```python
import mlflow, titanic_model as tm
mlflow_user = bao.secrets.kv.v2.read_secret_version(os.environ["MLFLOW_CREDENTIALS_PATH"],
                                                    mount_point="secret")["data"]["data"]
os.environ["MLFLOW_TRACKING_USERNAME"] = mlflow_user["username"]
os.environ["MLFLOW_TRACKING_PASSWORD"] = mlflow_user["password"]
mlflow.set_experiment("titanic")
logged = tm.log_to_mlflow(model, metrics, train_real)
mlflow.sklearn.load_model(f"models:/titanic-survival/{logged['version']}")
```

Models are stored with skops (no pickle). Loading accepts only the types listed in
`titanic_model.SKOPS_TRUSTED_TYPES` (`numpy.dtype` and `sklearn.tree._tree.Tree` for the random
forest); a new model type needs its own reviewed list.

## Rotate credentials

Increment the `data_json_wo_version` of the entry in `kubernetes/apps/mlflow/tofu/main.tf` and
push. Then:

| Entry | Also do |
| --- | --- |
| `platform/mlflow/jupyter` | `kubectl -n mlflow delete job mlflow-users`: Flux recreates the Job, which sets the new password (a rotated Secret alone does not re-run it) |
| `platform/mlflow/admin` | MLflow seeds the admin only into an empty auth database. Before the push, set the new password through the API with the old one (`PATCH /api/2.0/mlflow/users/update-password` as `admin`), then restart MLflow |
| `platform/mlflow/db`, `platform/mlflow/flask` | `kubectl -n mlflow rollout restart deploy/mlflow` |

## Upgrade the Titanic files in JupyterLab

`~/titanic/*` is copied only when missing, so an existing home keeps old copies. After an
upgrade, delete **both** `titanic.ipynb` and the modules it imports (`titanic_eda.py`,
`titanic_model.py`) and restart the pod; an old `titanic_model.py` has no `log_to_mlflow` and
section 7 fails with `AttributeError`.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `403` with "Invalid Host header - possible DNS rebinding attack detected" | MLflow 3.5+ accepts only the Host headers in `MLFLOW_SERVER_ALLOWED_HOSTS` (`helmrelease.yaml`): `mlflow.ai.local.test` and the Service names. Add the name you use there |
| UI shows "You do not have permission to access this resource" and the server logs `403` on `POST /ajax-api/...` | MLflow 3.5+ blocks POST requests whose `Origin` is not listed in `MLFLOW_SERVER_CORS_ALLOWED_ORIGINS` (`helmrelease.yaml`); it must contain `https://mlflow.ai.local.test` |
| `401` from the API | Missing or wrong credentials: check `MLFLOW_TRACKING_USERNAME` / `MLFLOW_TRACKING_PASSWORD` in the kernel |
| `Untrusted types found` when loading or logging a model | The model uses types not in `SKOPS_TRUSTED_TYPES`; review them and add them deliberately |
| Job `mlflow-users` fails with `get jupyter: 401` | Wrong admin credentials: compare `mlflow-admin` with `platform/mlflow/admin` |
| `AttributeError: module 'titanic_model' has no attribute 'log_to_mlflow'` | An old `titanic_model.py` in the home; see "Upgrade the Titanic files in JupyterLab" |
| JupyterLab gets `permission denied` from OpenBao | The `jupyter` policy is extended at OpenBao initialization; on an older cluster re-initialize OpenBao ([openbao.md](openbao.md#re-initialize)) |
