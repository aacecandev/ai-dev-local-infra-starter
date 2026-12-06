# Requirements

All requirements use EARS syntax with brackets. Template:

```
### REQ-XXX: <title>
- **Pattern:** Event-Driven | State-Driven | Ubiquitous | Optional | Unwanted
- **Requirement:** When [trigger], the system shall [response]
- **Rationale:** <why>
- **Acceptance Criteria:** <testable criteria>
- **Priority:** MVP | ADVANCED
- **Tests:** tests/specs/<file>
```

## Requirements

### REQ-001: Automated local environment bootstrap
- **Pattern:** Event-Driven
- **Requirement:** When [the user runs the mise environment-up task], the system shall [provision a QEMU virtual machine running Talos Linux v1.14.7 with Kubernetes v1.37.3 via OpenTofu, and bootstrap Flux to install the AI development tools from this Git repository]
- **Rationale:** Deploy a local environment automatically with the most common AI development tools, reproducibly and declaratively (GitOps).
- **Acceptance Criteria:**
  1. A single mise task (name TBD, e.g. `mise run up`) completes without manual steps.
  2. The VM runs Talos v1.14.7; `kubectl version` reports server v1.37.3.
  3. All Flux Kustomizations and HelmReleases report `Ready=True`.
  4. Running the task again on an existing environment makes no changes (idempotent OpenTofu plan).
- **Priority:** MVP
- **Notes:** Talos v1.14.7 supports Kubernetes 1.32.0-1.37.99 (verified in `pkg/machinery/compatibility/talos114`, 2026-11-29).
- **Tests:** `tests/specs/req-001-toolchain.sh`, `tests/specs/req-001-iac-vm.sh`, `tests/specs/req-001-iac-mise-tasks.sh`, `tests/specs/req-001-flux-layers.sh`, `tests/specs/req-001-up-down.sh`

### REQ-002: Base cluster infrastructure
- **Pattern:** Event-Driven
- **Requirement:** When [the Talos cluster finishes bootstrapping], the system shall [install Cilium as the CNI and OpenEBS hostpath as the default StorageClass before any other workload]
- **Rationale:** Talos starts without a CNI; no pod networking or persistent volumes exist until this layer is installed, so every later service depends on it.
- **Acceptance Criteria:**
  1. All nodes report `Ready`; Cilium status is healthy.
  2. `openebs-hostpath` is the default StorageClass and a test PVC binds.
  3. Platform services (REQ-003) reconcile only after this layer is `Ready` (Flux `dependsOn`).
- **Priority:** MVP
- **Depends on:** REQ-001
- **Tests:** `tests/specs/req-002-cilium-lb.sh`, `tests/specs/req-002-dns-host.sh`, `tests/specs/req-002-openebs.sh`

### REQ-003: MVP platform services
- **Pattern:** Event-Driven
- **Requirement:** When [Flux reconciles the cluster], the system shall [deploy RustFS, OpenBao, the CloudNativePG operator, Gitea and Jupyter]
- **Rationale:** Minimal integrated platform for AI development: object storage, secrets, databases, Git hosting and notebooks.
- **Acceptance Criteria:**
  1. Each service's HelmRelease/Kustomization reports `Ready=True`.
  2. Each service UI/API is reachable from the host.
- **Priority:** MVP
- **Depends on:** REQ-002
- **Tests:** `tests/specs/req-003-gitea.sh`, `tests/specs/req-003-jupyter.sh`, `tests/specs/req-003-cnpg.sh`, `tests/specs/req-003-external-secrets.sh`

### REQ-009: OpenBao as secrets store and certificate authority
- **Pattern:** Event-Driven
- **Requirement:** When [OpenBao starts for the first time], the system shall [unseal it automatically and initialize it declaratively with Kubernetes auth, a KV v2 secrets engine and a PKI engine holding the local CA, without issuing a root token]
- **Rationale:** One source of truth for secrets and certificates; no manual init/unseal step (REQ-001); the host-trusted local CA (REQ-008) signs every endpoint certificate through OpenBao.
- **Acceptance Criteria:**
  1. After a restart of the OpenBao pod, it reports `initialized=true, sealed=false` with no manual action.
  2. The PKI engine's CA certificate equals `.secrets/ca.crt`, and a certificate issued for `x.ai.local.test` verifies against it; issuing for a name outside `ai.local.test` is refused.
  3. A ServiceAccount bound to an allowed role reads a KV secret through Kubernetes auth; one without a role is denied.
  4. The unseal key and CA private key never appear in Git.
- **Priority:** MVP
- **Depends on:** REQ-002, REQ-008
- **Tests:** `tests/specs/req-008-secrets-init.sh`, `iac/tests/openbao.tftest.hcl`, `tests/specs/req-009-openbao.sh`, `tests/specs/req-003-external-secrets.sh`; live checks in `docs/guides/openbao.md`

### REQ-004: Jupyter access to the datasets
- **Pattern:** State-Driven
- **Requirement:** While [a Jupyter session is running], the system shall [provide read access to the raw datasets and write access to a separate feature schema in `datasets-db`, and no access to the RustFS bucket]
- **Acceptance Criteria:** From a notebook, without entering credentials manually: reading the raw tables (schema `titanic`) succeeds and writing them is denied; creating, writing and reading tables in schema `features` succeeds. JupyterLab has no RustFS user, no S3 keys in OpenBao it can read and no S3 settings in its pod; only Prefect loads data into the bucket and the database. The database credentials are read from OpenBao with hvac and never exported in the pod environment. (updated 2026-12-04, T-043: "Jupyter must no longer have S3 access, only Prefect, to load the data / Jupyter must have read access to the raw data, and write access to a different table (or is it a schema?) where it can do, for example, feature engineering for a feature store"; replaces the S3 access of T-019/T-034)
- **Priority:** MVP
- **Tests:** `tests/specs/req-004-rustfs.sh` (bucket `datasets`, policy, users), `tests/specs/req-003-jupyter.sh` (no S3 settings), `tests/specs/req-012-datasets-db.sh` (roles and schemas), `kubernetes/apps/prefect/flows/test_load_db.py` (grants against PostgreSQL)

### REQ-005: Jupyter access to OpenBao secrets
- **Pattern:** State-Driven
- **Requirement:** While [a Jupyter session is running], the system shall [provide read access to its OpenBao secrets]
- **Acceptance Criteria:** From a notebook, reading an allowed secret succeeds; reading a secret outside its policy is denied.
- **Priority:** MVP
- **Tests:** `tests/specs/req-009-openbao.sh` (policy and role `jupyter`), `tests/specs/req-003-jupyter.sh` (ServiceAccount, projected token, `VAULT_*`); live check in AI_INTERACTIONS.md (T-020)

### REQ-006: Jupyter push to Gitea
- **Pattern:** Event-Driven
- **Requirement:** When [the user pushes from a Jupyter session], the system shall [accept the push into the user's Gitea repository]
- **Acceptance Criteria:** `git push` from the Jupyter terminal to a Gitea repository succeeds without entering credentials manually.
- **Priority:** MVP
- **Tests:** `tests/specs/req-006-gitea-provision.sh`

### REQ-007: GPU passthrough to the VM
- **Pattern:** Optional Feature
- **Requirement:** Where [the host has an IOMMU-capable GPU], the system shall [provide mise tasks to bind the GPU to vfio-pci before the VM is created, attach it to the QEMU VM, and release it back to the host]
- **Acceptance Criteria:**
  1. Documented mise tasks bind and unbind the GPU (`gpu:bind`, `gpu:unbind`) and report its state (`gpu:status`).
  2. Inside the cluster, the GPU is visible to a test pod.
  3. When a GPU is attached, the VM boots with UEFI (OVMF) and `mise run up` checks that OVMF is installed before creating it. (added 2026-12-03)
- **Priority:** MVP
- **Notes:** Documentation for the task lives in docs/guides/.
  4. Where the GPU is enabled, the system shall [advertise it as `gpu_time_slices` time-sliced `nvidia.com/gpu` units (default 4)]; without a GPU no GPU component is installed. (added 2026-12-04)
  5. Where the GPU is enabled, the system shall [run JupyterLab from the CUDA PyTorch image with one `nvidia.com/gpu` unit and the `nvidia` RuntimeClass]; without a GPU JupyterLab runs the SciPy image with no GPU request. (added 2026-12-04)
- **Tests:** `tests/specs/req-007-gpu-vfio.sh`, `tests/specs/req-007-infra-gpu.sh`, `iac/tests/vm.tftest.hcl` (`gpu_enabled`), `iac/tests/flux.tftest.hcl` (`gpu_layer_only_with_gpu`, `gpu_settings_*`), `tests/specs/req-003-jupyter.sh` (T-026), `iac/tests/talos.tftest.hcl` (GPU label), `tests/specs/req-001-up-down.sh` (GPU checks)

### REQ-008: TLS for all endpoints
- **Pattern:** Ubiquitous
- **Requirement:** The system shall [serve every exposed endpoint over HTTPS with a certificate signed by the local CA]
- **Rationale:** Git and S3 clients send credentials; no plaintext even locally.
- **Acceptance Criteria:**
  1. `curl https://<service>.ai.local.test` from the host succeeds without `-k`.
  2. From Jupyter, git push to Gitea and S3 calls to RustFS verify TLS without disabling verification.
  3. Plain HTTP requests are redirected to HTTPS or refused.
- **Priority:** MVP
- **Depends on:** REQ-002
- **Tests:** `tests/specs/req-008-secrets-init.sh`, `tests/specs/req-008-ca-trust.sh`, `tests/specs/req-008-tls-gateway.sh`; criteria 1 and 3 checked live (`docs/guides/network.md`); criterion 2 with Jupyter (T-018..T-021)

### REQ-010: OpenBao as the source of truth for platform credentials
- **Pattern:** Event-Driven
- **Requirement:** When [a new cluster is created], the system shall [generate every platform credential inside OpenBao through OpenTofu run by tofu-controller, and deliver it to the applications only by reading OpenBao]
- **Rationale:** Today credentials are generated in the cluster (ESO `Password` generators, CloudNativePG, a provisioning Job) and copied to OpenBao with `PushSecret` (`IfNotExists`), so OpenBao is a copy that can drift: `CreatedOnce` never regenerates after a key change and `IfNotExists` never corrects a stale entry. One source of truth removes both failure modes.
- **Acceptance Criteria:**
  1. Generated passwords and keys are written with write-only attributes (`ephemeral` values, `data_json_wo`); they never appear in an OpenTofu plan or state. Every state is encrypted by OpenTofu (pbkdf2 + AES-GCM) with a passphrase generated on the host by `secrets:init`, stored in OpenBao at init and readable only by ESO. Only values that a provider requires as regular attributes live in a state, never in plaintext: the Gitea user `jupyter` password (`gitea_user.password`) and its API token (generated by Gitea); each such module declares the exception. (updated 2026-12-04)
  2. The cluster contains no `PushSecret` and no ESO `Password` generator; every application Secret comes from an `ExternalSecret` that reads OpenBao.
  3. The ESO policy is read-only; only the tofu-controller runner role can write under `secret/platform/`.
  4. A second reconciliation of the same configuration changes no value in OpenBao; incrementing the write-only version of an entry rotates it.
  5. Gitea (admin, database), RustFS (admin, `jupyter`) and JupyterLab (UI token, Gitea token, S3 keys) work on a new cluster with no manual step.
- **Priority:** MVP
- **Depends on:** REQ-009
- **Notes:** Applies to new clusters only (decision 2026-12-04): an existing cluster is migrated with `mise run down` + `mise run up`, because the first write replaces the values the applications already use. Losing `.secrets/tofu-state-passphrase.sops` makes every encrypted state unreadable; re-initializing OpenBao restores the passphrase from it.
- **Tests:** `tests/specs/req-010-tofu-controller.sh` (every Terraform object and module), `tests/specs/req-010-no-cluster-generated-secrets.sh` (no PushSecret or generator, ESO read-only), `tests/specs/req-009-openbao.sh` (`tofu-runner`, passphrase), `tests/specs/req-003-gitea.sh`, `tests/specs/req-006-gitea-provision.sh`, `tests/specs/req-004-rustfs.sh`, `iac/tests/openbao.tftest.hcl`; criteria 1-5 verified live on a new cluster (T-033, AI_INTERACTIONS.md)

### REQ-011: Titanic dataset and synthetic data with Prefect
- **Pattern:** Event-Driven
- **Requirement:** When [the platform is up], the system shall [make the Titanic dataset available in the RustFS bucket `datasets`]; when [a user runs the synthetic-data deployment by hand and the original dataset exists], the system shall [write SDV synthetic rows to the same bucket] (updated 2026-12-05, REQ-028: TVAE fitted on the cleaned features, was GaussianCopula on the raw CSV)
- **Rationale:** A known tabular dataset and a reproducible synthetic copy give notebooks and pipelines data to work with from the first `up`, through an orchestrator with a UI and run history (Prefect, decision 2026-12-04).
- **Acceptance Criteria:**
  1. Prefect server and a process worker run in namespace `prefect` (restricted Pod Security), UI at `https://prefect.ai.local.test` behind basic auth (`platform/prefect/admin`), database on CloudNativePG; both credentials generated in OpenBao (`platform/prefect/db`).
  2. Deployment `titanic-ingest` runs after registration and uploads `titanic/titanic.csv` (pinned source, SHA-256 checked) to `datasets`; a second run leaves the existing object alone.
  3. Deployment `titanic-synthetic` has no schedule. Run by hand, it writes `titanic/synthetic/titanic_synthetic_<UTC timestamp>.csv` (default 891 rows) and logs the seed and the SDV quality score. Without a `seed` parameter each run draws a random one (different rows every run); with one, the run is reproducible (updated 2026-12-04). If `titanic/titanic.csv` is missing, the run fails and writes nothing.
  4. The worker reads the S3 keys of RustFS user `prefect` (`platform/rustfs/prefect`) from OpenBao with hvac (policy `prefect` reads that path only); no AWS keys in its pod environment.
- **Priority:** ADVANCED
- **Depends on:** REQ-004, REQ-010
- **Tests:** `tests/specs/req-011-prefect.sh`

### REQ-012: Datasets database
- **Pattern:** Event-Driven
- **Requirement:** When [the Titanic dataset or a synthetic copy lands in the `datasets` bucket], the system shall [load it into the PostgreSQL database `datasets` so that JupyterLab and other applications can query it with a read-only role]
- **Rationale:** Step 1 of the MLOps path: one SQL source for notebooks, training, serving and monitoring; the consumers beyond JupyterLab are not known yet (decision 2026-12-04).
- **Acceptance Criteria:**
  1. CloudNativePG cluster `datasets-db` in namespace `datasets` (restricted Pod Security), database `datasets`, owner `app` (Prefect loads schema `titanic`), role `jupyter` (`SELECT` on `titanic`; owns schema `features` for feature engineering) and read-only role `reader` for other applications (`SELECT` on `titanic` and `features`); credentials generated in OpenBao (`platform/datasets-db/owner`, `platform/datasets-db/jupyter`, `platform/datasets-db/reader`). (updated 2026-12-04, T-043)
  2. Flow `titanic-load-db` writes `titanic.original` (replaced in one transaction) and `titanic.synthetic` (each synthetic object once, with its `source_key`, `seed` and `run_id`); a second run with nothing new changes nothing.
  3. `titanic-ingest` and `titanic-synthetic` end by running the load, so the database follows the bucket; the load also runs by hand.
  4. The Prefect worker reads the owner credentials and JupyterLab the `jupyter` credentials from OpenBao with hvac (policies `prefect` and `jupyter`); none are in a pod environment. (updated 2026-12-04, T-043)
- **Priority:** ADVANCED
- **Depends on:** REQ-010, REQ-011
- **Tests:** `tests/specs/req-012-datasets-db.sh`, `kubernetes/apps/prefect/flows/test_load_db.py`

### REQ-013: Titanic notebook
- **Pattern:** Event-Driven
- **Requirement:** When [the environment is brought up], the system shall [provide a JupyterLab notebook that runs EDA and data visualization on the Titanic data in `datasets-db` and trains a model with code importable by a training flow]
- **Rationale:** Explore and train interactively first; the same training code is promoted to a Prefect flow with MLflow later (steps 2 and 3).
- **Acceptance Criteria:**
  1. `titanic.ipynb`, `titanic_eda.py` and `titanic_model.py` are in the JupyterLab home after `up`; an existing copy is not overwritten.
  2. The notebook reads `titanic.original` and `titanic.synthetic` from `datasets-db` as `jupyter`, cleans them with `titanic_eda.py` (duplicates, invalid target or class, impossible values, imputation; same rules for synthetic rows), shows EDA (shape, types, missing values, survival rates) and plots, writes engineered features to schema `features`, trains a model through `titanic_model.py` and reports its test metrics. (updated 2026-12-04, T-043)
  3. The trained model is logged and registered in MLflow (`titanic-survival`, REQ-014); nothing is saved under the JupyterLab home. (updated 2026-12-04, T-047; until MLflow existed it was saved under the home)
  4. `titanic_eda.py` (cleaning) and `titanic_model.py` (training) have no notebook or cluster dependency (DataFrame in, DataFrame or fitted model and metrics out), so a flow can import them unchanged. (updated 2026-12-04, T-044)
- **Priority:** ADVANCED
- **Depends on:** REQ-012
- **Tests:** `tests/specs/req-013-titanic-notebook.sh`, `kubernetes/apps/titanic-code/test_titanic_model.py`, `kubernetes/apps/titanic-code/test_titanic_eda.py`

### REQ-014: MLflow tracking server and model registry
- **Pattern:** Event-Driven
- **Requirement:** When [a notebook or a flow trains a model], the system shall [record its parameters, metrics and artifacts in MLflow and register the model, with one authenticated MLflow user per client]
- **Rationale:** Step 2 of the MLOps path: runs and models need a shared, versioned home before a training flow (step 3) and an inference API (step 4) can use them; the Titanic notebook stops saving models in the JupyterLab home.
- **Acceptance Criteria:**
  1. MLflow (chart `community-charts/mlflow`, pinned) runs in namespace `mlflow` (restricted Pod Security), UI and API at `https://mlflow.ai.local.test`, backend and auth databases on CloudNativePG (`mlflow-db`), artifacts in the RustFS bucket `mlflow` served by MLflow (clients need no S3 access).
  2. Basic auth is on: an admin user and a `jupyter` user, created by a Job through the MLflow API (a second run changes nothing); unauthenticated requests get 401.
  3. Every credential (database, admin, `jupyter`, S3 keys of the RustFS user `mlflow`, Flask secret key) is generated in OpenBao by tofu and read by ExternalSecrets or hvac; JupyterLab reads only `platform/mlflow/jupyter`, never from its pod environment.
  4. The Titanic notebook logs parameters, metrics and the fitted pipeline to MLflow and registers the model `titanic-survival`, through `titanic_model.py`.
- **Priority:** ADVANCED
- **Depends on:** REQ-010, REQ-013
- **Tests:** `tests/specs/req-014-mlflow.sh`, `kubernetes/apps/titanic-code/test_titanic_model.py`

### REQ-015: Flux Web UI
- **Pattern:** Ubiquitous
- **Requirement:** The system shall [serve a read-only Flux Web UI at `https://flux.ai.local.test` from a standalone deployment separate from the Flux Operator]
- **Rationale:** See the state of every Flux object (sources, Kustomizations, HelmReleases) without the CLI, without giving the UI the operator's cluster-admin privileges.
- **Acceptance Criteria:**
  1. HelmRelease `flux-web` (chart `flux-operator`, pinned to the operator version) with `web.serverOnly: true` and its own ServiceAccount; the UI is anonymous and read-only (no reconcile, suspend, resume, restart or delete actions).
  2. HTTPRoute `flux.ai.local.test` to the `flux-web` Service (port 9080).
  3. The Flux Operator's embedded UI is off (`WEB_SERVER_PORT=0`), so only `flux-web` serves the UI.
- **Priority:** ADVANCED
- **Depends on:** REQ-001, REQ-008
- **Tests:** `tests/specs/req-015-flux-web.sh`, `iac/tests/flux.tftest.hcl`

### REQ-016: JupyterLab dark theme
- **Pattern:** Ubiquitous
- **Requirement:** The system shall [start JupyterLab with the dark theme by default]
- **Rationale:** User preference for the shared notebook environment.
- **Acceptance Criteria:** JupyterLab's application settings (`overrides.json`) set `JupyterLab Dark` as the theme in both images (with and without GPU); a user can still switch theme from the UI.
- **Priority:** ADVANCED
- **Depends on:** REQ-003
- **Tests:** `tests/specs/req-003-jupyter.sh`

### REQ-017: Gitea repository for the Titanic project
- **Pattern:** Event-Driven
- **Requirement:** When [the platform is up], the system shall [provide the Gitea repository `mlops/titanic`, owned by the organization `mlops`, writable by `jupyter`]
- **Rationale:** A home in Git for the Titanic code (notebook, cleaning and training modules) that later steps (training flow, DVC) can use.
- **Acceptance Criteria:**
  1. Organization `mlops` and repository `mlops/titanic` (private, default branch `main`), created by a tofu-controller module as a one-time copy (migration, not a mirror) of https://github.com/aacecandev/ai-dev-local-infra-starter. (updated 2026-12-05, REQ-022 / T-063)
  2. `jupyter` is a collaborator with write permission; from JupyterLab, `git clone https://gitea.ai.local.test/mlops/titanic.git` and a push to `main` succeed without entering credentials.
  3. Branch `main` rejects force pushes and deletion.
- **Priority:** ADVANCED
- **Depends on:** REQ-006, REQ-010
- **Tests:** `tests/specs/req-017-gitea-titanic.sh`

### REQ-018: Homepage with a button per exposed service
- **Pattern:** Ubiquitous
- **Requirement:** The system shall [serve a start page at `https://home.ai.local.test` with one button for every service exposed through an HTTPRoute]
- **Rationale:** One entry point to every UI and API of the platform (translated user request: "install Homepage with Flux, with a button for each of the services we expose with HTTPRoute").
- **Acceptance Criteria:**
  1. Homepage (`ghcr.io/gethomepage/homepage`, pinned) is deployed by Flux in namespace `homepage` (restricted Pod Security, read-only root filesystem, no Kubernetes API token, no cluster integration).
  2. Every HTTPRoute hostname of every Flux layer (except Homepage's own) has a button whose link is `https://<hostname>`, and every button points at an existing route; the spec test fails otherwise.
  3. Homepage answers only for `home.ai.local.test` (`HOMEPAGE_ALLOWED_HOSTS`); its readiness probe sends that Host.
- **Priority:** ADVANCED
- **Depends on:** REQ-008
- **Tests:** `tests/specs/req-018-homepage.sh`

### REQ-019: Browse the OpenBao secrets with fzf
- **Pattern:** Event-Driven
- **Requirement:** When [an operator runs `mise run bao:secrets`], the system shall [list every secret path under `secret/` in OpenBao, let the operator pick one with fzf and print it]
- **Rationale:** Platform credentials live only in OpenBao (REQ-010); reading one should not need remembering paths or typing the admin login by hand (translated user request: "a mise function to access the apps' secrets in OpenBao using fzf").
- **Acceptance Criteria:**
  1. `mise run bao:secrets [-- <query>]` logs in as `admin` with the password from `.secrets/openbao-admin-password.sops`, passed over stdin (never on a command line or in the pod environment), and revokes the token on exit.
  2. The fzf list holds every leaf path under `secret/`; the preview shows field names and version only; the chosen secret is printed with `bao kv get`.
  3. Without a terminal it prints the best match of `<query>` (fzf filter), and fails with a message when there is no query or no match.
  4. fzf is pinned in `mise.toml`.
- **Priority:** ADVANCED
- **Depends on:** REQ-009, REQ-010
- **Tests:** `tests/specs/req-019-bao-secrets.sh`

### REQ-020: Dependency updates with Renovate
- **Pattern:** Event-Driven
- **Requirement:** When [a pinned version in the repository has a newer release], the system shall [open a pull request that updates it, through Renovate running in GitHub Actions as a GitHub App]
- **Rationale:** Every version in this repository is pinned (charts, images, providers, tools, actions); updating them by hand does not scale (translated user request: "create a Renovate GitHub workflow, use Mafyuh/iac as inspiration").
- **Acceptance Criteria:**
  1. `.github/workflows/renovate.yaml` runs Renovate (pinned) every 6 hours, on demand (with dry run) and after a config change; actions are pinned by SHA; the workflow's own token is read-only and Renovate uses a 1-hour GitHub App token (`RENOVATE_APP_CLIENT_ID`, `RENOVATE_APP_PRIVATE_KEY`).
  2. `.github/renovate.json5` extends local presets in `.renovate/` (Conventional Commit messages, labels, groups, custom managers), like Mafyuh/iac; nothing is merged automatically.
  3. Versions no built-in manager finds (Talos, Kubernetes, Flux Operator, Cilium, Gateway API, JupyterLab images, `prefectTag`, the MLflow digest) carry a `# renovate:` comment read by a custom manager; the hash-locked Prefect flow requirements are excluded (updated by hand).
  4. The config and the presets are validated by the `renovate-config-validator` pre-commit hook (`--strict`).
  5. `docs/guides/renovate.md` holds the GitHub App setup (permissions, installation, variable and secret).
- **Priority:** ADVANCED
- **Depends on:** none
- **Tests:** `tests/specs/req-020-renovate.sh`; `renovate --platform=local --dry-run=extract` (manual, see the guide)

### REQ-021: Training flow with promotion in MLflow
- **Pattern:** Event-Driven
- **Requirement:** When [new Titanic rows are loaded into `datasets-db`, or an operator runs it], the system shall [retrain the model with the notebook's cleaning and training code, register the new version of `titanic-survival` in MLflow as the user `prefect`, and set the alias `champion` on it when it beats the current champion]
- **Rationale:** Step 3 of the MLOps path: training moves from the notebook to an orchestrated, repeatable flow; `champion` is what serving (step 4) loads.
- **Acceptance Criteria:**
  1. `titanic_eda.py` and `titanic_model.py` exist once (`kubernetes/apps/titanic-code/`) and reach both JupyterLab and the Prefect worker unchanged.
  2. Deployment `titanic-train`: reads `titanic.original`, cleans with `titanic_eda.clean()`, trains on a fixed stratified split with `titanic_model.train()`, logs and registers a new version with `titanic_model.log_to_mlflow()`.
  3. `titanic-load-db` runs `titanic-train` when it loaded new rows; `titanic-train` also runs by hand.
  4. Superseded by REQ-028 criterion 3 (2026-12-05): the training reads `titanic.joined`, tests on a fixed set of real passengers and promotes only when there is no champion, when that real test set changed, or when the ROC AUC on it is higher. Still true: the flow never loads the champion's model (it reads the metric and fingerprint its run recorded), and an MLflow error other than a missing alias fails the run instead of promoting.
  5. MLflow user `prefect` (credentials `platform/mlflow/prefect`, read by policy `prefect`); the registered model `titanic-survival` exists and both `jupyter` and `prefect` can add versions to it.
- **Priority:** ADVANCED
- **Depends on:** REQ-012, REQ-013, REQ-014
- **Tests:** `tests/specs/req-021-training-flow.sh`, `kubernetes/apps/prefect/flows/test_train.py`

### REQ-022: Harbor registry on RustFS
- **Pattern:** Ubiquitous
- **Requirement:** The system shall [run a Harbor registry at `https://harbor.ai.local.test` that stores images and charts in a RustFS bucket and takes every credential from OpenBao]
- **Rationale:** Step 4 (inference API) builds images and may publish Helm charts; they need a registry inside the platform.
- **Acceptance Criteria:**
  1. HelmRelease `harbor` (chart `harbor` 1.19.4) in namespace `harbor`; `externalURL` `https://harbor.ai.local.test`; HTTPRoute on the `main` Gateway; Trivy off.
  2. Image and chart storage is S3 on the RustFS bucket `harbor` (endpoint `http://rustfs-io.rustfs.svc:9000`, redirects off), with its own RustFS user `harbor` and a policy limited to that bucket.
  3. Database on CloudNativePG (`harbor-db`, database `registry`); Redis internal; volumes on `openebs-hostpath`.
  4. The admin password, the encryption key, the core, jobservice, registry and CSRF secrets, the registry credentials, the database owner and the S3 keys are generated by tofu into `platform/harbor/*` and `platform/rustfs/harbor` and reach Harbor through ExternalSecrets; the token signing certificate comes from the OpenBao issuer. The chart generates no credential (`helm template` twice gives the same output).
  5. Homepage has a Harbor button; the OpenBao guide lists the Harbor credentials.
- **Priority:** ADVANCED
- **Depends on:** REQ-003, REQ-008, REQ-010
- **Tests:** `tests/specs/req-022-harbor.sh`

### REQ-023: Gitea Actions with a runner in Kubernetes mode
- **Pattern:** Event-Driven
- **Requirement:** When [a workflow in a Gitea repository is triggered], the system shall [run each job as its own unprivileged pod in namespace `gitea-actions`, through a runner registered with a token generated in OpenBao]
- **Rationale:** Step 4 needs CI inside the platform (image builds, releases) without Docker-in-Docker.
- **Acceptance Criteria:**
  1. Gitea has Actions enabled; actions named without a host resolve on github.com.
  2. A global runner registration token of at least 32 characters is generated by tofu into `platform/gitea/runner-token`; Gitea (`GITEA_RUNNER_REGISTRATION_TOKEN`) and the runner read it through ExternalSecrets. No token is created by hand.
  3. Runner `docker.gitea.com/runner` pinned, StatefulSet in namespace `gitea-actions`, labels with the `kubernetes://` scheme only (no Docker), job pods in the same namespace; its Role only manages pods, pod exec and logs, and Secrets in that namespace.
  4. Namespace `gitea-actions` enforces Pod Security `baseline` (Kaniko builds as root without privileges); the runner itself runs as non-root; job pods get no ServiceAccount token.
- **Priority:** ADVANCED
- **Depends on:** REQ-003, REQ-010
- **Tests:** `tests/specs/req-023-gitea-actions.sh`

### REQ-024: Release pipeline with semantic versioning
- **Pattern:** Event-Driven
- **Requirement:** When [commits reach `main` of a Gitea repository with this pipeline], the system shall [derive the next semantic version from their Conventional Commit messages, tag and release it in Gitea, and build every image under `images/` with Kaniko and push it to Harbor with that version]
- **Rationale:** Step 4 publishes versioned images; versions follow the commits instead of being chosen by hand.
- **Acceptance Criteria:**
  1. `scripts/next-version.sh` prints the next version from the commits since the last `vX.Y.Z` tag: a breaking change (`!:` or `BREAKING CHANGE:`) bumps major, `feat` minor, `fix` or `perf` patch; no such commit prints nothing; without a tag it starts from `0.0.0`.
  2. `.gitea/workflows/release.yaml` runs on pushes to `main`: computes the version, pushes the tag, creates the Gitea release, and builds each `images/<name>/Dockerfile` with `osscontainertools/kaniko-action` (pinned by commit SHA) to `harbor.ai.local.test/mlops/<name>:<version>`, in a `kaniko` job pod without a checkout or Docker.
  3. Harbor project `mlops` and a robot account limited to push and pull in it; its secret is generated by tofu, stored in `platform/harbor/ci-robot` and set as the Gitea organization `mlops` secret `HARBOR_PASSWORD` (user in the variable `HARBOR_USERNAME`).
  4. Job pods trust the local CA (`ca.crt` from the OpenBao issuer): Git over HTTPS to Gitea and Kaniko pulls and pushes to Harbor work without disabling TLS verification.
- **Priority:** ADVANCED
- **Depends on:** REQ-022, REQ-023
- **Tests:** `tests/specs/req-024-release.sh`

### REQ-025: Inference API for the Titanic champion
- **Pattern:** Event-Driven
- **Requirement:** When [a client posts passenger data to `https://serving.ai.local.test/predict`], the system shall [return the survival probability from the version of `titanic-survival` that holds the alias `champion` in MLflow]
- **Rationale:** Step 4 of the MLOps path: the champion chosen by the training flow (REQ-021) is served.
- **Acceptance Criteria:**
  1. The Talos nodes trust the local CA (`TrustedRootsConfig`), so pods pull images from `harbor.ai.local.test`.
  2. `images/serving/` (FastAPI): `GET /healthz`, `GET /model` (name, version, run of the loaded champion), `POST /predict` (passengers with `pclass`, `sex`, `age`, `sib_sp`, `parch`, `fare`, `embarked`; invalid input 422). It loads `@champion` at start and reloads it when the alias moves, without a restart.
  3. Built by the release pipeline into `harbor.ai.local.test/mlops/serving:<version>`; Flux deploys the latest semver tag pinned by digest with a `ResourceSetInputProvider` (`OCIArtifactTag`) and a `ResourceSet`, without commits to Git.
  4. MLflow user `serving` without any write permission (it reads through MLflow's default READ permission); a pull-only Harbor robot for the cluster; both generated by tofu into OpenBao (REQ-010). HTTPRoute `serving.ai.local.test`, Homepage button; Pod Security restricted.
- **Priority:** ADVANCED
- **Depends on:** REQ-014, REQ-021, REQ-022, REQ-024
- **Tests:** `tests/specs/req-025-serving.sh`, `iac/tests/talos.tftest.hcl`, `images/serving/tests/`

### REQ-026: Monitoring platform and inference API metrics
- **Pattern:** Ubiquitous
- **Requirement:** The system shall [collect metrics of the cluster and of the inference API in Prometheus, show them in Grafana and alert when the API has no champion loaded or its errors rise]
- **Rationale:** Step 5 of the MLOps path: know whether the served model is up, which version it is and how it behaves.
- **Acceptance Criteria:**
  1. HelmRelease `kube-prometheus-stack` (pinned) in namespace `monitoring`: Prometheus (7 days, `openebs-hostpath`), Alertmanager, Grafana with its admin from OpenBao (`platform/grafana/admin`) and dashboards from ConfigMaps of any namespace; Prometheus picks up ServiceMonitors and PrometheusRules of every namespace; scrape targets Talos does not expose are off.
  2. HTTPRoutes `grafana.ai.local.test` and `prometheus.ai.local.test`, Homepage buttons, credentials in the OpenBao guide.
  3. The API exposes `/metrics`: requests by endpoint and status, latency, loaded champion version, reloads by outcome, predicted probabilities; model reloads appear in its logs.
  4. ServiceMonitor for the API, a Grafana dashboard, and PrometheusRules: no champion loaded, 5xx ratio above 5 %, API down.
- **Priority:** ADVANCED
- **Depends on:** REQ-010, REQ-025
- **Tests:** `tests/specs/req-026-monitoring.sh`, `images/serving/tests/`

### REQ-027: Prediction log and data drift
- **Pattern:** Event-Driven
- **Requirement:** When [the inference API answers `/predict`, and periodically afterwards], the system shall [store each input with its prediction in `datasets-db`, compare the recent inputs with the training data, and publish a drift report and a drift result that Grafana shows and alerts on]
- **Rationale:** Step 5 of the MLOps path: notice when the passengers the model sees stop looking like the ones it learned from.
- **Acceptance Criteria:**
  1. `serving.predictions` in `datasets-db` (created by the bootstrap, owned by `app`): every predicted passenger with the model version, probability and outcome. The API writes as role `serving` (generated by tofu into `platform/datasets-db/serving`), which can only insert; writing happens in the background and a database problem drops rows (counted in `/metrics`) without failing `/predict`.
  2. Deployment `titanic-drift` (Prefect, scheduled): compares the inputs of a recent window with `titanic.original` per feature with Evidently, stores the result in `serving.drift` (drift share, dataset drift, per-feature results, rows compared) and the HTML report in MLflow (experiment `titanic-monitoring`); a window with too few rows is skipped and recorded as such.
  3. Grafana reads `serving` through the `reader` role (datasource from OpenBao credentials) with a drift panel; a PrometheusRule or Grafana alert fires on dataset drift.
  4. `mise run serving:traffic [count]` sends `count` passengers (default 50, the minimum a drift run compares) picked at random from `titanic.original` to `/predict`, one request each, and fails when a request fails or the table is empty.
- **Priority:** ADVANCED
- **Depends on:** REQ-012, REQ-021, REQ-025, REQ-026
- **Tests:** `tests/specs/req-027-drift.sh`, `tests/specs/req-027-serving-traffic.sh`, `images/serving/tests/test_prediction_log.py`, `kubernetes/apps/prefect/flows/test_drift.py`

### REQ-028: Training on original and synthetic data, evaluated on real passengers
- **Pattern:** Event-Driven
- **Requirement:** When [synthetic passengers are generated and loaded], the system shall [rebuild `titanic.joined` (original plus synthetic), retrain on it, evaluate only on a fixed set of real passengers, and promote the new version only when it predicts them better]
- **Rationale:** Closes the loop: new data reaches training without a hand-made step, and synthetic rows can only replace the champion if they help on real passengers.
- **Acceptance Criteria:**
  1. Synthetic passengers come from TVAE fitted on the cleaned features (`titanic_eda.clean()`, the 7 features and `survived`, explicit types); the choice is backed by a comparison report (`docs/experiments/2026-12-05-synthesizers.md`).
  2. `titanic-load-db` rebuilds `titanic.joined` (original rows plus every synthetic row, column `source`) on every load and starts `titanic-train` when it changed.
  3. `titanic-train` and the notebook hold out a fixed 20 % of `titanic.original` as the test set and train on `titanic.joined` minus those rows; the new version gets `champion` when there is none, when that real test set changed (the original data changed, scores not comparable), or when its ROC AUC on the real test set is higher; synthetic rows alone never promote a version that is not better. Replaces REQ-021 criterion 4.
  4. `mise run titanic:synthetic [rows] [seed]` starts the synthetic generation (which loads the database and retrains).
- **Priority:** ADVANCED
- **Depends on:** REQ-011, REQ-012, REQ-013, REQ-021
- **Tests:** `tests/specs/req-028-joined-training.sh`, `kubernetes/apps/prefect/flows/test_synthetic.py`


### REQ-029: One Flux Kustomization per application
- **Pattern:** Ubiquitous
- **Requirement:** The system shall [reconcile each application under `kubernetes/apps/` with its own Flux Kustomization, generated by a Flux Operator ResourceSet, that depends on `platform-config` and on the applications it needs]
- **Rationale:** With a single `apps` Kustomization, one unhealthy application keeps the whole layer not Ready and hides the state of the others, and the order between applications is not declared anywhere.
- **Acceptance Criteria:**
  1. A ResourceSet `apps` in `flux-system` has one input per directory listed in `kubernetes/apps/kustomization.yaml`, and generates for each a Kustomization with the same name, path `./kubernetes/apps/<name>`, `wait: true`, `prune: true`, `dependsOn` `platform-config` plus the input's dependencies, and `substituteFrom` the `gpu-settings` ConfigMap.
  2. Dependencies follow what each application consumes: `gitea-actions`, `harbor` and `jupyter` on `gitea`; `prefect` on `datasets-db` and `mlflow`; `titanic-code` on none (jupyter and prefect mount its ConfigMaps, so waiting for them would deadlock); `serving` on `datasets-db`, `mlflow`, `harbor` and `gitea-actions` (REQ-030). Every dependency names another input.
  3. `layers.yaml` no longer declares the `apps` Kustomization; `kubernetes/apps/kustomization.yaml` stays as the list of applications used by the spec tests.
  4. The rationale and the dependency graph are documented in `docs/architecture/flux-layers.md`.
- **Priority:** ADVANCED
- **Depends on:** REQ-001
- **Tests:** `tests/specs/req-029-app-kustomizations.sh`, `tests/specs/req-001-flux-layers.sh`

### REQ-030: First serving image built without manual steps
- **Pattern:** Event-Driven
- **Requirement:** When [the `serving` application reconciles and Harbor has no semver tag of `mlops/serving`], the system shall [dispatch the Gitea release workflow of `mlops/titanic` and wait until the tag exists, so the inference API deploys on a new cluster with no manual step]
- **Rationale:** `mlops/titanic` is created as a copy of this repository, so no push reaches Gitea and the release pipeline (REQ-024) never runs by itself. Without an image the provider `serving-image` stays not Ready and the Kustomization `serving` fails its health check.
- **Acceptance Criteria:**
  1. The Kustomization `serving` depends on `harbor` and `gitea-actions` (plus REQ-029's dependencies) and waits up to 30m; the other applications keep 10m.
  2. `.gitea/workflows/release.yaml` also runs on `workflow_dispatch`. A dispatch with no release due rebuilds the images of the highest existing `vX.Y.Z` tag, with no new tag and no release.
  3. A Gitea user `release-bot` with write permission on `mlops/titanic` only; its token (scope `write:repository`) is written to OpenBao `platform/gitea/release-bot` by OpenTofu.
  4. A Job `serving-image-bootstrap` in `serving` (Pod Security `restricted`, no ServiceAccount token, image pinned by digest, TLS verified against the local CA, recreated by Flux when it changes): it ends when Harbor lists a semver tag of `mlops/serving`; otherwise, unless a release run is queued or running, it dispatches `release.yaml` on `main` and polls Harbor until the tag appears; it fails after 3 runs without a tag or 30 minutes.
  5. `docs/guides/serving.md` explains the first image; `docs/architecture/flux-layers.md` lists the new dependency.
- **Priority:** ADVANCED
- **Depends on:** REQ-024, REQ-025, REQ-029
- **Tests:** `tests/specs/req-030-serving-image-bootstrap.sh`, `kubernetes/apps/serving/bootstrap/test_bootstrap_image.py`, `tests/specs/req-029-app-kustomizations.sh`

### REQ-031: Flux controllers sized for dependency chains
- **Pattern:** Ubiquitous
- **Requirement:** The system shall [run the Flux controllers with the Flux Operator `medium` cluster size, so a Kustomization whose dependency became ready is retried within seconds]
- **Rationale:** Layers and applications reconcile through `dependsOn` chains (REQ-029). Without a size, the controllers keep the Flux defaults and a Kustomization waiting on a dependency is requeued less often, which adds waiting time to each link of the chain on a new cluster.
- **Acceptance Criteria:**
  1. The `FluxInstance` rendered into the Talos machine config sets `spec.cluster.size = "medium"` (kustomize-controller and helm-controller: concurrency 10, CPU limit 2000m, memory limit 1Gi, dependency requeue 5s).
  2. `cluster.type` stays `kubernetes`; components, distribution and sync are unchanged.
  3. Not in scope: webhooks (GitHub cannot reach the cluster behind the libvirt NAT), sharding, in-memory `/tmp` and Helm cache tuning (15 Kustomizations).
- **Priority:** ADVANCED
- **Depends on:** REQ-001, REQ-029
- **Tests:** `iac/tests/flux.tftest.hcl` (`flux_after_cilium`)


### REQ-032: User guides for deploying and operating the environment
- **Pattern:** Ubiquitous
- **Requirement:** The system shall [document, for a user of a fork, how to deploy the environment and how to extend it: buckets, Gitea repositories, secrets, Gitea workflows, Jupyter notebooks, Prefect flows, new services, PostgreSQL databases, Harbor images, Grafana dashboards and alerts, and Flux troubleshooting]
- **Rationale:** The platform is the product (README); a user who forks it needs to add their own components through Git and Flux without reverse-engineering the Titanic example.
- **Acceptance Criteria:**
  1. One guide per topic under `docs/guides/`, each with steps that use the existing mechanisms (Flux, tofu-controller, OpenBao, External Secrets) and a way to check the result.
  2. The README lists the guides in two sections: deployment and operation.
- **Priority:** MVP
- **Depends on:** REQ-001
- **Tests:** structural (links resolve; paths cited in guides exist)

### REQ-033: Stop and start the environment without destroying it
- **Pattern:** Event-Driven
- **Requirement:** When [the user runs `mise run stop`], the system shall [shut the VM down gracefully and keep its disk, so that `mise run start` brings the same cluster back with its data, OpenBao secrets included]
- **Rationale:** `mise run down` destroys the VM and every volume; a user who only wants to free host memory or reboot the host should not rebuild the environment (~15 min) or lose data.
- **Acceptance Criteria:**
  1. `mise run stop` runs `talosctl shutdown --force` (no drain on the single node), falls back to an ACPI shutdown when the Talos API does not answer, and waits until libvirt reports the VM `shut off`; it never destroys or undefines anything.
  2. `mise run start` starts the libvirt network and the VM when needed and waits until the node is `Ready`.
  3. Both tasks fail with a clear message after a timeout, and are no-ops when the VM is already in the target state.
  4. OpenBao keeps its data (PVC on the VM disk) and unseals itself on start (static seal, REQ-009).
- **Priority:** MVP
- **Depends on:** REQ-001, REQ-009
- **Tests:** `tests/specs/req-033-stop-start.sh`
