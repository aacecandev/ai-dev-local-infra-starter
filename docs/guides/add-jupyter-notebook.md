# Add a notebook to JupyterLab

Notebooks reach JupyterLab in two ways. Pick the one that fits:

| Way | Where the notebook lives | Survives a pod restart | Reaches other forks |
| --- | --- | --- | --- |
| Create it in the UI | The home volume `jupyter-home` (10 Gi PVC) | Yes | No (unless you push it with git) |
| Ship it in the repository | `kubernetes/apps/jupyter/notebooks/`, copied into `~/<folder>` on pod start | Yes (copied only when absent) | Yes |

JupyterLab is at `https://jupyter.ai.local.test`. The login token is in OpenBao
(`platform/jupyter/token`) and is exposed as the Secret `jupyter-token`:

```bash
mise exec -- kubectl -n jupyter get secret jupyter-token -o jsonpath='{.data.token}' | base64 -d
```

## Prerequisites

- A running cluster with your fork as the Flux source ([getting-started.md](getting-started.md)).
- The `mise` toolchain of the repository (`mise exec -- kubectl ...`).

## What a notebook already has inside the pod

| Need | How | Source |
| --- | --- | --- |
| Gitea (clone, push) | Git credential helper for `https://gitea.ai.local.test`, user `jupyter` | `deployment.yaml` (`GIT_CONFIG_*`), Secret `jupyter-git` |
| OpenBao (read only) | `VAULT_ADDR`, `VAULT_ROLE`, `VAULT_K8S_TOKEN_PATH`, `VAULT_CACERT`; policy `jupyter` reads `secret/jupyter/*` and two platform secrets | [openbao.md](openbao.md) |
| `datasets-db` | `DATASETS_DB_HOST`, `DATASETS_DB_NAME`, `DATASETS_DB_CREDENTIALS_PATH`; role `jupyter` | [datasets-db.md](datasets-db.md#query-from-jupyterlab) |
| MLflow | `MLFLOW_TRACKING_URI`, `MLFLOW_CREDENTIALS_PATH`; user `jupyter` | [mlflow.md](mlflow.md) |
| TLS to the platform | CA bundle in `SSL_CERT_FILE`, `REQUESTS_CA_BUNDLE`, `GIT_SSL_CAINFO` | `deployment.yaml` |

There are no S3 keys: read data through `datasets-db`. Passwords are never in the environment;
read them from OpenBao with `hvac` (the snippet in [datasets-db.md](datasets-db.md#query-from-jupyterlab)).

Python packages: the image has the usual science stack (`scipy-notebook`, or `pytorch-notebook`
in GPU mode). Install anything else from the notebook with `%pip install <package>`. It lands in
the image layer, so it is lost when the pod restarts: put it in the first cell of the notebook.

## Option A: create it in the UI

1. Open `https://jupyter.ai.local.test` and log in with the token.
2. **File > New > Notebook**, and save it as `~/mynotebook/mynotebook.ipynb`.
3. To keep it in Git, open a terminal in JupyterLab and push it to a repository in Gitea
   ([create-gitea-repository.md](create-gitea-repository.md)); the credential helper supplies the token:

   ```bash
   cd ~/mynotebook && git init -b main
   git remote add origin https://gitea.ai.local.test/<owner>/mynotebook.git
   git add . && git commit -m "feat: first notebook" && git push -u origin main
   ```

## Option B: ship it with the repository

The Titanic notebook is the pattern. `kubernetes/apps/jupyter/kustomization.yaml` puts it in a
ConfigMap, and the init container `seed-notebooks` in `deployment.yaml` copies it into the home.

1. Add the notebook (clear its outputs first):

   ```text
   kubernetes/apps/jupyter/notebooks/mynotebook.ipynb
   ```

2. List it in the ConfigMap generator of `kubernetes/apps/jupyter/kustomization.yaml`:

   ```yaml
   configMapGenerator:
     - name: jupyter-notebooks
       namespace: jupyter
       files:
         - notebooks/titanic.ipynb
         - notebooks/mynotebook.ipynb
   ```

   The name gets a hash suffix, so the change rolls the pod.

3. Add it to the `seed-notebooks` loop in `kubernetes/apps/jupyter/deployment.yaml`
   (the loop only copies a file that is missing, so your edits survive restarts):

   ```yaml
   mkdir -p /home/jovyan/mynotebook &&
   for f in /notebooks/mynotebook.ipynb; do
   [ -e /home/jovyan/mynotebook/$(basename $f) ] || cp $f /home/jovyan/mynotebook/; done
   ```

   Keep the existing `titanic` command and join the two with `&&`. Do not write `${...}` in this
   block: Flux substitutes those variables.

4. Commit and push to your fork:

   ```bash
   git add kubernetes/apps/jupyter
   git commit -m "feat(jupyter): add mynotebook"
   git push
   ```

## Share code with a Prefect flow

`kubernetes/apps/titanic-code/` holds Python modules (`titanic_eda.py`, `titanic_model.py`) written
once and used twice. Its `kustomization.yaml` generates the ConfigMap `titanic-code` in the
namespaces `jupyter` and `prefect` (fixed name, no hash). JupyterLab copies the files into
`~/titanic`; the Prefect worker mounts them at `/opt/titanic` and has it on `PYTHONPATH`.

To share a module `mymodule.py`: put it in `kubernetes/apps/titanic-code/`, add it under both
`files:` lists in its `kustomization.yaml`, and add it to the `for f in ...` list of
`seed-notebooks` (`/titanic-code/mymodule.py`). Unit tests sit next to the modules
(`test_titanic_eda.py`).

## Check it

```bash
mise exec -- flux reconcile kustomization apps --with-source
mise exec -- kubectl -n jupyter rollout status deploy/jupyter
mise exec -- kubectl -n jupyter logs deploy/jupyter -c seed-notebooks
mise exec -- kubectl -n jupyter exec deploy/jupyter -- ls /home/jovyan/mynotebook
```

Then open `https://jupyter.ai.local.test`: `mynotebook/mynotebook.ipynb` is in the file browser.

| Symptom | Cause and fix |
| --- | --- |
| The old version of the notebook is still there | The init container never overwrites. Delete the file in JupyterLab and restart the pod (`kubectl -n jupyter rollout restart deploy/jupyter`) to get the repository copy |
| `seed-notebooks` in `CrashLoopBackOff` | The shell command in `deployment.yaml` is malformed or a listed file is missing from the ConfigMap |
| `permission denied` from OpenBao in a notebook | The policy `jupyter` reads only `secret/jupyter/*` and the two platform secrets above. A new secret needs a policy change ([create-secret.md](create-secret.md)) |
