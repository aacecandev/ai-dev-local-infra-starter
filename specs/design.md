# Design

## Overview
A single command (`mise run up`) provisions a local Kubernetes environment for AI development: one QEMU/KVM VM running Talos Linux v1.14.7 with Kubernetes v1.37.3, created by OpenTofu, then configured declaratively by Flux from this GitHub repository.

Scope: local, single-user, single-node (MVP). Out of scope: multi-node, multi-user, production hardening.

## Architecture

```
host
├── mise tasks ──► OpenTofu (iac/)
│                  ├── libvirt: network (dnsmasq *.ai.local.test -> Gateway IP), pool, volumes,
│                  │            VM (+ GPU hostdev, REQ-007)
│                  └── talos:   machine config, bootstrap, kubeconfig/talosconfig in .secrets/
│                               inline manifests, applied in order once the API is up:
│                               Gateway API CRDs -> Cilium (REQ-002) -> Flux Operator + FluxInstance
├── .secrets/ (git-ignored): age key, local CA, OpenBao static unseal key; OpenTofu ships the
│              unseal key and CA to the cluster as a Talos inline Secret (REQ-009)
├── host trust store: local CA certificate (installed by a mise task)
└── systemd-resolved split DNS: ~ai.local.test -> libvirt dnsmasq

VM: Talos single node (Cilium CNI, no kube-proxy)
└── Flux (GitRepository: GitHub, kubernetes/flux/cluster)
    ├── infra-base        Cilium LB IPAM pool + L2 policy, OpenEBS hostpath            REQ-002
    ├── infra-gpu         NVIDIA device plugin (time slicing) [optional]  <- infra-base  REQ-007
    ├── infra-platform    OpenBao (static seal, self-init: k8s auth, KV, PKI with local CA),
    │                     External Secrets, cert-manager, CNPG operator, RustFS  <- infra-base  REQ-003, REQ-009
    ├── platform-config   ClusterSecretStore, cert-manager Vault ClusterIssuer (OpenBao PKI),
    │                     wildcard cert, HTTPS Gateway, buckets, DBs  <- infra-platform  REQ-008
    └── apps              Gitea (CNPG Postgres), JupyterLab, Prefect, datasets-db  <- platform-config  REQ-003..006, REQ-011, REQ-012
```

Cilium and Flux are installed by Talos, not by Flux: Flux needs a CNI to run. Each Flux layer is a `Kustomization` with `wait: true` and `dependsOn` (`<-` above), so a layer reconciles only after the one it depends on is healthy.

## Components
| Component | Layer | Responsibility | Requirements |
|-----------|-------|----------------|--------------|
| mise | host | Task entry point (`up`, `down`, `secrets:init`, `gpu:bind`/`gpu:unbind`/`gpu:status`, DNS setup) | REQ-001, REQ-007 |
| OpenTofu (`dmacvicar/libvirt`, `siderolabs/talos`, `hashicorp/helm`, `hashicorp/http`, `hashicorp/local`) | host | VM lifecycle, Talos bootstrap, rendering Cilium and Flux into the machine config | REQ-001 |
| Talos Linux v1.14.7 / Kubernetes v1.37.3 | VM | OS and cluster | REQ-001 |
| Flux (Flux Operator + `FluxInstance`) | Talos inline manifest (OpenTofu) | GitOps reconciliation from GitHub | REQ-001 |
| Cilium | Talos inline manifest (OpenTofu); LB pool + L2 policy in infra-base | CNI, LB IPAM, L2 announcements, Gateway API | REQ-002 |
| OpenEBS hostpath | infra-base | Default StorageClass | REQ-002 |
| cert-manager | infra-platform (issuer in platform-config) | Vault `ClusterIssuer` backed by the OpenBao PKI engine, wildcard certificate for the Gateway | REQ-008, REQ-009 |
| NVIDIA device plugin | infra-gpu | Time-sliced GPU | REQ-007 |
| OpenBao | infra-platform | Secrets (KV v2) and certificate authority (PKI with the local CA); static-seal auto-unseal and declarative self-init | REQ-003, REQ-005, REQ-009 |
| External Secrets Operator | infra-platform | Sync OpenBao secrets into Kubernetes Secrets | REQ-004..006 |
| CloudNativePG operator | infra-platform | Postgres clusters (Gitea DB) | REQ-003 |
| RustFS | infra-platform | S3 object storage; data bucket | REQ-003, REQ-004 |
| Gitea | apps | Git hosting; Postgres via CNPG | REQ-003, REQ-006 |
| JupyterLab | apps | Single-user notebooks with S3, OpenBao, Gitea and GPU access | REQ-003..007 |
| datasets-db | apps | PostgreSQL (CNPG) `datasets`: raw Titanic tables (`titanic`) loaded by Prefect; role `jupyter` reads them and owns `features`; read-only `reader` for other apps | REQ-012 |
| MLflow | apps | Tracking server and model registry: basic auth (admin + one user per client), CNPG `mlflow-db`, artifacts in RustFS bucket `mlflow` served by MLflow | REQ-014 |
| Prefect | apps | Flow orchestration: server (CNPG Postgres, basic auth) + process worker; Titanic ingest and manual SDV synthetic flows | REQ-011 |

## Data Model
| Data | Store | Notes |
|------|-------|-------|
| Datasets and artifacts | RustFS bucket `datasets` | Written and read only by the Prefect flows (S3 SDK); JupyterLab has no S3 access (REQ-004); `titanic/titanic.csv` and `titanic/synthetic/` (REQ-011) |
| Git repositories | Gitea (PVC) + CNPG Postgres | |
| Secrets | OpenBao (PVC) | Static unseal key and CA in `.secrets/` (host) and in a Talos inline Secret; no root token is kept |
| Notebooks | Jupyter PVC | `~/titanic/` seeded on start from `kubernetes/apps/jupyter/notebooks` (notebook) and `kubernetes/apps/titanic-code` (modules, shared with the Prefect worker, REQ-021), never overwritten; models go to MLflow (REQ-014; until then `~/titanic/models/`, REQ-013) |
| Runs, metrics and models | MLflow: CNPG `mlflow-db` (`mlflow`, `mlflow_auth`), RustFS bucket `mlflow` | Artifacts proxied by MLflow; clients need no S3 access (REQ-014) |
| Flow runs and deployments | Prefect server, CNPG Postgres `prefect-db` | |
| Tabular datasets | CNPG Postgres `datasets-db`, schema `titanic` | Loaded from the bucket by `titanic-load-db`; `titanic.loads` keeps it idempotent (REQ-012) |

## Interfaces
| Endpoint | Purpose |
|----------|---------|
| `https://gitea.ai.local.test` | Gitea UI and Git over HTTP |
| `https://jupyter.ai.local.test` | JupyterLab |
| `https://prefect.ai.local.test` | Prefect UI/API (basic auth) |
| `https://mlflow.ai.local.test` | MLflow UI/API (basic auth) |
| `https://flux.ai.local.test` | Flux Web UI (read-only, anonymous) |
| `https://home.ai.local.test` | Homepage: a button for every service above (REQ-018) |
| `https://bao.ai.local.test` | OpenBao UI/API |
| `https://s3.ai.local.test` / `https://rustfs.ai.local.test` | RustFS S3 API / console |

All endpoints are HTTPS only, terminated at the Gateway with a wildcard certificate `*.ai.local.test` (REQ-008).

## Decisions
| Date | Decision | Rationale | Alternatives |
|------|----------|-----------|--------------|
| 2026-11-29 | VM network: libvirt NAT `192.168.200.0/24` (node fixed lease `.10`, DHCP `.100`-`.199`, LB pool `.200`-`.250`); Talos `metal` qcow2 from Image Factory as base volume with a qcow2 overlay; GPU hostdevs `managed = false` | Avoids host routes and Kubernetes pod/service CIDRs; pre-bound vfio devices must not be rebound by libvirt | `default` libvirt network (192.168.122.0/24, shared) |
| 2026-11-29 | Single Talos node (control plane schedulable) for MVP | Lowest resource usage; GPU passthrough targets one VM | 1 CP + 1 worker; configurable node count (ADVANCED) |
| 2026-11-29 | OpenTofu with `dmacvicar/libvirt` (VM, network, volumes, PCI `hostdev`) + `siderolabs/talos` (machine config, bootstrap, kubeconfig) | VM lifecycle and GPU passthrough declared in IaC; requires libvirtd on host | Raw QEMU via `local-exec` scripts |
| 2026-11-29 | Flux installed by the Flux Operator (`FluxInstance`), shipped as Talos inline manifests after Cilium; public repository synced without credentials; branch selectable with `flux_ref` | Same mechanism as Cilium (one `tofu apply`, no `flux bootstrap` step, no deploy key); the operator keeps Flux itself up to date | `flux bootstrap github` (needs a write token and pushes to the repository) |
| 2026-11-29 | Flux GitRepository source: GitHub `aacecandev/ai-dev-local-infra-starter` | Simplest bootstrap; avoids Gitea chicken-and-egg | Local OCI artifact via `flux push artifact` for offline use (ADVANCED); staged GitHub→Gitea switch |
| 2026-11-29 | Cilium 1.20.5 and Gateway API v1.6.3 CRDs rendered by OpenTofu (`hashicorp/helm` `helm_template`, `hashicorp/http`) into Talos `cluster.inlineManifests`, CRDs first; LB IPAM pool and L2 policy reconciled by Flux | Flux needs a CNI to schedule its controllers; the node becomes Ready inside the same `tofu apply`; the Cilium operator only checks for Gateway API CRDs at startup | Flux HelmRelease for Cilium (deadlock: no CNI for Flux); OpenTofu `helm_release` (state-managed release outside Talos) |
| 2026-11-29 | Service exposure: Cilium Gateway API + LB IPAM + L2 announcements on the libvirt network; hostnames `*.ai.local.test` resolved by libvirt dnsmasq | No extra ingress component; hostname routing | NodePort; Ingress NGINX/Traefik |
| 2026-11-30 | **Superseded 2026-12-04 (REQ-010).** Generated credentials reach OpenBao through External Secrets `PushSecret` (`updatePolicy: IfNotExists`, `deletionPolicy: None`); the ESO policy can write only under `secret/platform/` (data and metadata) | Credentials generated in the cluster (ESO `Password` generators, CNPG) also live in the secrets store; ESO cannot overwrite anything outside its prefix | OpenTofu writing to OpenBao from the host; a config Job with an admin token |
| 2026-11-30 | OpenBao is both the secrets store and the CA: static seal (32-byte key from `secrets:init`) and self-initialization (Kubernetes auth, KV v2, PKI with the imported local CA, policies); the unseal key and CA reach the cluster as a Talos inline Secret rendered by OpenTofu; admin access through a `userpass` user whose password `secrets:init` generates (self-init reads it from an environment variable, the CA bundle from a file); cert-manager issues through a Vault `ClusterIssuer`. Order: OpenBao (T-013) -> External Secrets (T-014) -> cert-manager + Gateway (T-011) | No SOPS decryption inside the cluster, so the age key never leaves the host; no manual init/unseal; one CA for every endpoint. Trade-off: unseal key and CA private key live in the Talos machine config and the local OpenTofu state (both outside Git); cert-manager reaches OpenBao over in-cluster HTTP until the Gateway exists | SOPS-decrypted CA `ClusterIssuer` and unseal key via Flux (age key in the cluster); manual `bao operator init` |
| 2026-11-29 | ~~superseded 2026-11-30~~ OpenBao auto-init/unseal: mise generates unseal key and root token, stored SOPS+age-encrypted outside Git; project-specific age key in git-ignored `.secrets/age.key` | Satisfies REQ-001 "no manual steps" while keeping secrets out of Git | Dev mode (non-persistent); documented manual unseal |
| 2026-11-29 | Single-user JupyterLab (Deployment + ServiceAccount); requests a time-sliced GPU when REQ-007 is enabled | Local single-user environment; GPU shareable with future workloads (vLLM) | JupyterHub (not needed) |
| 2026-11-29 | GPU stack (when REQ-007 enabled): Talos Image Factory schematic with NVIDIA extensions (`nvidia-open-gpu-kernel-modules-production`, `nvidia-container-toolkit-production`; updated 2026-11-29: open modules, since Blackwell/RTX 50xx is not supported by the proprietary `nonfree-kmod-nvidia`) + NVIDIA device plugin with time-slicing config | Talos requires GPU drivers as system extensions; time slicing shares one GPU across pods | Full NVIDIA GPU Operator with driver and toolkit disabled (more components for the same result) |
| 2026-11-29 | Secret delivery: External Secrets Operator (OpenBao `ClusterSecretStore`, Kubernetes auth) syncs RustFS keys, Gitea token and DB credentials into Secrets; Jupyter also authenticates directly to OpenBao with its ServiceAccount for in-notebook access | Standard tools (S3 SDKs, git) read env/files; direct access covers REQ-005 | Kubernetes auth only with OpenBao Agent sidecar |
| 2026-11-29 | TLS from the MVP (updated 2026-11-30: issued through OpenBao PKI): cert-manager with a local CA (generated by mise), wildcard `*.ai.local.test` on the Gateway; CA trusted by the host and mounted into Jupyter | Avoid plaintext credentials for git and S3 clients | HTTP only in MVP |
| 2026-11-29 | Project-specific age key and local CA in git-ignored `.secrets/`; env (`SECRETS_DIR`, `SOPS_AGE_KEY_FILE`, `CA_DOMAIN`) in `mise.toml`; CA name-constrained to `ai.local.test` | Isolation from the user's global SOPS setup; trusting the CA cannot affect other domains | Reuse `~/.config/sops/age/keys.txt` |
| 2026-11-29 | GPU bind/unbind at boot via initramfs `init-top` script setting `driver_override=vfio-pci` (Debian/Ubuntu initramfs-tools); bind is a manual pre-step, `up` only checks state; Linux hosts only | Module load order cannot keep `nvidia` off the GPU; binding needs sudo and a reboot, so it cannot run inside `up` | Runtime unbind via sysfs (fails while the host uses the GPU); softdep/blacklist rules |
| 2026-12-03 | With a GPU, the VM boots with UEFI (OVMF `OVMF_CODE_4M.fd`, per-VM NVRAM from `OVMF_VARS_4M.fd`); without a GPU it keeps SeaBIOS | SeaBIOS cannot map the 16 GiB 64-bit BAR of an RTX 5080: the VM hung before Talos and never took a DHCP lease. Verified live: with OVMF the lease arrives in ~20 s | UEFI for every VM (changes the working non-GPU path); `<os firmware='efi'>` autoselect (picked an AMD SEV ROM that AppArmor refused) |
| 2026-12-04 | GPU layer: OpenTofu adds the `infra-gpu` Flux Kustomization as a Talos inline manifest only in GPU mode, substituting `GPU_REPLICAS` from `gpu_time_slices`; the layer installs the NVIDIA device plugin (chart 0.20.2) with the `nvidia` RuntimeClass and a time-slicing ConfigMap; Talos labels the node `nvidia.com/gpu.present=true` | The GPU flag lives in OpenTofu; Flux content stays in Git. The chart only schedules on labelled nodes, and its config sidecar ignores ConfigMap changes, so a pod annotation carries the replica count | GPU Operator from OpenTofu (driver and toolkit already come from Talos extensions); a static layer in `layers.yaml` (installed without a GPU) |
| 2026-12-04 | Jupyter GPU: one Deployment with `image: ${JUPYTER_IMAGE}` (scipy-notebook without GPU, pytorch-notebook `cuda13-pytorch-2.14.1` with GPU), `runtimeClassName: ${JUPYTER_RUNTIME_CLASS}` and `nvidia.com/gpu: ${JUPYTER_GPUS}`; OpenTofu writes the ConfigMap `flux-system/gpu-settings` (`nvidia`/`1` or `runc`/`0`) and the `apps` layer substitutes it; RuntimeClass `runc` in `infra-base` | Same fields in both modes, only values change: no migration of `apps` out of Git (deleting the old `apps` Kustomization would prune Gitea and its PVCs) and a single owner per object. A zero limit on a resource absent from the node schedules (verified) | `apps` declared by OpenTofu with `spec.patches`; a separate `apps-gpu` layer patching the same Deployment; two Jupyter instances with KEDA scale-to-zero (user declined) |
| 2026-12-04 | RustFS through the RustFS Operator (chart 0.0.9): `Tenant rustfs` declares the `datasets` bucket, the `datasets-rw` policy and the `jupyter` user; credentials from ESO generators, copied to OpenBao | Declarative buckets, users and policies without Jobs or scripts; fits the generate-in-cluster credential flow. STS and the operator console off | Standalone chart + curl SigV4 provisioning Job; COSI (`BucketClaim`/`BucketAccess`): driver, sidecar and upstream controller are alpha, and there is a single consumer |
| 2026-12-04 | REQ-010: OpenBao is the source of truth. tofu-controller (`infra-platform`) runs OpenTofu modules in the cluster (every `Terraform` object and its runner in `flux-system`, declared next to its app): `ephemeral "random_password"` + `vault_kv_secret_v2.data_json_wo` (versioned with `data_json_wo_version`) for every generated credential; the Gitea provider creates the user `jupyter` and its token (`write:repository`, `read:user`) and writes it to OpenBao. Applications read with `ExternalSecret` only; CloudNativePG takes its app credentials from OpenBao (`bootstrap.initdb.secret`). Runner role `tofu-runner` (Kubernetes auth, self-init) writes `secret/platform/*`; ESO becomes read-only. States stay in the tofu-controller Kubernetes backend, encrypted by OpenTofu state encryption with a pbkdf2 passphrase: `secrets:init` generates it on the host (SOPS), OpenBao self-init stores it at `secret/platform/tofu/state` (runner role denied, ESO reads), and an ExternalSecret renders `TF_ENCRYPTION` for the runner pod. New clusters only | One writer, no drift between OpenBao and the cluster; generated values never in a state; rotation is an explicit version bump in Git. The Gitea token keeps minimal scopes and is only stored encrypted. The passphrase survives an OpenBao re-init (it lives in `.secrets/`) | Keep generating in the cluster + PushSecret (drift seen with `CreatedOnce`/`IfNotExists`); a curl seeder Job with OpenBao password policies (second mechanism next to the Gitea token); OpenTofu from the host (`up`); SSH key instead of the token (private key also in state, Gitea SSH disabled, no scopes); the `jupyter` password for git (no state, but full account access); migrating existing clusters in place (`tofu import` or rotating every app); Gitea as the state backend (it does not encrypt, OpenTofu does, and the module that configures Gitea would keep its state in Gitea); the OpenBao transit key provider (it only authenticates with a static token: someone would have to mint and rotate one for the runner) |
| 2026-12-04 | REQ-011: Prefect (over a plain Job, DVC or Airflow) for the Titanic flows, with a UI and run history. Process worker: flow runs execute in its pod, whose ServiceAccount `prefect-worker` is the OpenBao identity (role `prefect`, reads only `platform/rustfs/prefect`). Flow code in a ConfigMap; deps hash-locked (`flows/uv.lock`) and installed by an init container into an emptyDir, since the repo has no image registry. Synthetic data: SDV GaussianCopula; `seed` empty draws a random one, a given seed reproduces a run. Policy and role stay in the OpenBao self-init (not tofu) so `tofu-runner` never gets policy-writing rights | Orchestrator with UI; least privilege |
| 2026-12-04 | REQ-012: shared PostgreSQL `datasets-db` (over DuckDB in notebooks) because consumers beyond JupyterLab are expected. Owner `app` loads, role `reader` only SELECTs (default privileges from `postInitApplicationSQL`; `reader` gets LOGIN through `managed.roles`). The load is chained after ingest and synthetic and keyed by the S3 object (`titanic.loads`), so it is idempotent | Single SQL source; least privilege |
| 2026-12-04 | REQ-013: the notebook ships from Git in a ConfigMap and an init container copies it with `cp -n` (fresh environments get it, user edits survive restarts). Cleaning lives in `titanic_eda.py` and training in `titanic_model.py` (DataFrame in, DataFrame or fitted pipeline and metrics out, no cluster imports) so the step 3 training flow promotes both unchanged and cleans exactly as the notebook does | Interactive first, same code in production |
| 2026-12-04 | REQ-004 changed (T-043): JupyterLab loses its S3 access (RustFS user, keys, S3 settings); only Prefect loads data. Notebooks read raw data in schema `titanic` and write derived data in schema `features` (a schema, not a table, so JupyterLab can create any number of feature tables without touching the raw ones), as role `jupyter`; `reader` stays for other apps | One writer per layer: Prefect for raw, JupyterLab for features |
| 2026-12-04 | REQ-014: MLflow from `community-charts/mlflow` with basic auth and one MLflow user per client (user decision), created by a Job through the MLflow API; artifacts proxied by MLflow (`--serve-artifacts`) so JupyterLab keeps no S3 access; models stored with skops (no pickle) with explicitly trusted types; the Flask secret key comes from OpenBao through `valuesFrom` (the chart would generate it in the cluster); `MLFLOW_SERVER_ALLOWED_HOSTS` lists the Gateway and Service names (MLflow 3.5+ rejects other Host headers) | Least privilege; one model registry for notebooks, flows and serving |
| 2026-12-04 | REQ-015: Flux Web UI standalone (`flux-web`, chart `flux-operator` with `web.serverOnly`, read-only ServiceAccount, anonymous without actions; user decision) instead of the operator's embedded UI, which runs with the operator's cluster-admin binding and is turned off with `WEB_SERVER_PORT=0` patched into `install.yaml`. The chart NetworkPolicy is off: it admits only pods from namespaces and would drop the Cilium Gateway | Least privilege for the UI |
| 2026-12-04 | REQ-016: JupyterLab dark theme through `overrides.json` mounted as the application settings directory (a default, not a lock: user settings win). REQ-017: organization `mlops` owns `mlops/titanic` (user decision), `jupyter` is a collaborator with write; `main` is protected against force push and deletion but accepts direct pushes; created by a tofu-controller module as the Gitea admin (read ephemerally, nothing secret in state); two provider 0.8.1 defaults (`ignore_whitespace_conflicts`, `migration_mirror_interval`) are pinned/ignored so reconciliations do not drift | Shared home for the project code; low ceremony for the single writer |
| 2026-12-05 | REQ-021: training moves to the Prefect flow `titanic-train`, importing the notebook's `titanic_eda.py` and `titanic_model.py` from one shared kustomization (`kubernetes/apps/titanic-code`, a ConfigMap per namespace; kustomize cannot load files from another kustomization). `titanic-survival` is created by the MLflow admin and both clients get EDIT, so whoever trains first does not lock the other out. Promotion is an alias (`champion`), moved only when the new version's ROC AUC on the same held-out rows beats the champion's | Same code in notebook and flow; serving reads one stable alias |
