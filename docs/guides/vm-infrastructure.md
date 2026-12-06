# Cluster infrastructure (OpenTofu + libvirt + Talos)

`iac/` creates the Talos VM on the local libvirt daemon and bootstraps the cluster with Cilium and
Flux (REQ-001, REQ-002; T-004, T-005, T-009, T-006). It is a single OpenTofu root module with
local, git-ignored state.

## Bootstrap sequence

```mermaid
sequenceDiagram
  participant T as OpenTofu
  participant L as libvirt
  participant N as Talos node
  participant G as GitHub
  T->>L: network, pool, Talos image, VM
  L->>N: boot (maintenance mode, DHCP 192.168.200.10)
  T->>N: apply machine config
  T->>N: bootstrap etcd
  N->>N: inline manifests: Gateway API CRDs, Cilium, OpenBao namespace + bootstrap Secret, Flux Operator, FluxInstance
  N->>G: Flux pulls kubernetes/flux/cluster
  T->>N: fetch kubeconfig, write .secrets/
```

## What it creates

| Resource | Default |
|----------|---------|
| NAT network `ai-dev` | `192.168.200.0/24`, router/DNS `192.168.200.1`, DHCP `.100`-`.199` |
| Fixed lease for the node | `192.168.200.10` (MAC `52:54:00:a1:de:10`) |
| DNS | dnsmasq answers `*.ai.local.test` with the Gateway IP `192.168.200.200` |
| Storage pool `ai-dev` | `/var/lib/libvirt/images/ai-dev` |
| Talos image | Image Factory `metal-amd64.qcow2`, Talos `v1.14.7`, extension `qemu-guest-agent` |
| VM `ai-dev-node` | 8 vCPU (host-passthrough), 24 GiB RAM, 100 GiB qcow2 disk on the base image |
| Trusted roots | The local CA (`.secrets/ca.crt`) as a Talos `TrustedRootsConfig`: containerd pulls images from `harbor.ai.local.test` (REQ-025) |

Addresses `.200`-`.250` stay outside DHCP for the Cilium LoadBalancer pool (T-023). Full
address plan, ports and DNS flows: [network.md](network.md).
Every default is a variable in `iac/variables.tf`.

## Requirements

- `libvirtd` running and the user in the `libvirt` group (`qemu:///system`).
- Network access to `factory.talos.dev`.

## Usage

`mise run up` runs everything below in order and checks that the final plan is empty. The
steps:

```bash
mise run tofu:init
mise run tofu:plan
mise run tofu:apply
mise run tofu:output      # node_ip, gateway_ip, dns_server, talos_installer_image
```

| Task | Runs in `iac/` |
|------|----------------|
| `tofu:init` | `tofu init -input=false` |
| `tofu:fmt` | `tofu fmt -recursive` |
| `tofu:validate` | `tofu validate` |
| `tofu:test` | `tofu test` (mocked providers) |
| `tofu:plan` | `tofu plan` |
| `tofu:apply` | `tofu apply` (asks for confirmation) |
| `tofu:destroy` | `tofu destroy` (asks for confirmation) |
| `tofu:output` | `tofu output` |

Arguments after `--` go to tofu, e.g. `mise run tofu:output -- -json`.

The VM boots Talos in maintenance mode. The same apply then configures it (T-005):

- Single control-plane node, schedulable, Kubernetes `1.37.3`, endpoint `https://192.168.200.10:6443`.
- No flannel and no kube-proxy: Cilium 1.20.5 replaces both. OpenTofu renders it (`iac/cilium.tf`,
  values in `iac/cilium-values.yaml`) together with the Gateway API v1.6.3 CRDs, and Talos applies
  them as inline manifests once the API server is up, so the node turns `Ready` in the same apply.
  To change Cilium, edit the version or values and run `mise run tofu:apply`.
- Writes `.secrets/kubeconfig` and `.secrets/talosconfig` (mode 0600). `mise.toml` exports
  `KUBECONFIG` and `TALOSCONFIG`, so `kubectl` and `talosctl` work from the repository.

- Flux: the Flux Operator (v0.64.0) and a `FluxInstance` (Flux 2.10.x) ride in the same machine
  config after Cilium (`iac/flux.tf`). Flux syncs `kubernetes/flux/cluster` from the public GitHub
  repository, branch `main`, with no credentials. To test a branch before merging it:
  `mise run tofu:apply -- -var flux_ref=refs/heads/<branch>` (the branch must be pushed).
- Homepage (REQ-018): `https://home.ai.local.test`, a start page with a button for every service
  exposed through an HTTPRoute (`kubernetes/apps/homepage/config/services.yaml`, grouped into
  Platform, Data and ML). It only links: no widgets, no cluster or Docker access. Adding a route
  without its button fails `tests/specs/req-018-homepage.sh`.
- Flux Web UI (REQ-015): `https://flux.ai.local.test`, read-only and anonymous (no reconcile,
  suspend, resume, restart or delete). It runs standalone as `flux-web`
  (`kubernetes/platform-config/flux-web`, chart `flux-operator` with `web.serverOnly`) with its
  own read-only ServiceAccount; the operator's embedded UI, which would run with the operator's
  cluster-admin binding, is off (`WEB_SERVER_PORT=0`, patched into `install.yaml` by
  `iac/flux.tf`). Anyone who reaches the URL sees every Flux object (not Secrets or ConfigMaps).

### Stop and start without destroying (REQ-033)

```bash
mise run stop    # Talos graceful shutdown, waits until the VM is shut off (up to 5 min)
mise run start   # starts the libvirt network and the VM, waits until the node is Ready
```

`stop` keeps the VM disk, so every volume survives: OpenBao data (`data-openbao-0` on
`openebs-hostpath`), databases, RustFS buckets, Gitea and Harbor. On `start`, OpenBao unseals
itself with the static seal key ([openbao.md](openbao.md)) and Flux reconciles the rest within a
few minutes. If the Talos API does not answer, `stop` sends an ACPI shutdown instead. `mise run
down` is the one that destroys the VM and its data.

The OpenTofu state (`iac/terraform.tfstate`, git-ignored) holds the Talos machine secrets.

## Flux layers

`kubernetes/flux/cluster/layers.yaml` declares one Flux `Kustomization` per layer, except
`infra-gpu`, which OpenTofu adds only in GPU mode (`iac/flux.tf`). Each one has
`wait: true`, so a layer reconciles only after the one it `dependsOn` is healthy:

| Layer | Path | Depends on |
|-------|------|------------|
| `infra-base` | `kubernetes/infra-base` (Cilium LB IP pool `.200`-`.250`, L2 announcements; OpenEBS hostpath default StorageClass) | - |
| `infra-gpu` | `kubernetes/infra-gpu` (GPU mode only: NVIDIA device plugin, time slicing, see [gpu-passthrough.md](gpu-passthrough.md)) | `infra-base` |
| `infra-platform` | `kubernetes/infra-platform` (OpenBao, see [openbao.md](openbao.md); External Secrets; cert-manager; CloudNativePG operator) | `infra-base` |
| `platform-config` | `kubernetes/platform-config` | `infra-platform` |
| `apps` | `kubernetes/apps` | `platform-config` |

Check them with `mise exec -- flux get kustomizations`.
`mise run tofu:destroy` removes the VM, volumes, pool and network.

## GPU passthrough (optional, REQ-007)

1. Bind the GPU to `vfio-pci` and reboot: `mise run gpu:bind` ([gpu-passthrough.md](gpu-passthrough.md)).
2. Confirm it with `mise run gpu:status`.
3. Pass every function of the GPU (full `lspci -D` addresses):

```bash
mise run tofu:apply -- -var 'gpu_pci_addresses=["0000:01:00.0","0000:01:00.1"]'
```

With a GPU, the machine config loads the `nvidia`, `nvidia_uvm`, `nvidia_drm` and `nvidia_modeset` modules, and the Talos schematic adds `nvidia-open-gpu-kernel-modules-production` and
`nvidia-container-toolkit-production`. The open modules are required for Blackwell GPUs
(RTX 50xx). The hostdevs use `managed = false`: libvirt does not rebind the devices,
because they are already bound to `vfio-pci` at host boot.

## Tests

`tests/specs/req-001-iac-vm.sh` runs `tofu fmt -check`, `tofu validate` and `tofu test`
(`iac/tests/vm.tftest.hcl`) with mocked providers, without libvirtd or network access.

## Troubleshooting

`Could not open '.../ai-dev-talos-*.qcow2': Permission denied` when the VM starts: AppArmor
blocked QEMU from reading the backing image. Check with
`sudo grep 'apparmor="DENIED"' /var/log/audit/audit.log | grep ai-dev` (with auditd the denials
go there, not to the kernel log). The VM disk uses a file source for this reason: virt-aa-helper
only grants access to the backing image of file-type disks.

## Host DNS

```bash
mise run dns:host     # resolvectl on the libvirt bridge: ~ai.local.test -> 192.168.200.1 (sudo)
mise run dns:status   # read-only
mise run dns:remove   # revert the bridge (sudo)
resolvectl query jupyter.ai.local.test   # 192.168.200.200
```

Only `*.ai.local.test` goes to the libvirt dnsmasq; the bridge is not a default route, so other
names keep using your normal resolvers. The setting lives on the bridge link and is lost when
the libvirt network is recreated or the host reboots: rerun `dns:host`.

## Storage

`openebs-hostpath` (OpenEBS LocalPV 4.6.2, `kubernetes/infra-base/openebs`) is the default
StorageClass. Volumes are directories under `/var/mnt/openebs` on the node's system disk (the
EPHEMERAL partition), so they share the 100 GiB VM disk. Talos bind-mounts `/var/mnt` into the
kubelet container, which hostpath volumes need. Reclaim policy `Delete`: deleting a claim deletes
its data. Volumes are `WaitForFirstConsumer` and cannot be expanded.

## Databases

The CloudNativePG operator (`kubernetes/infra-platform/cloudnative-pg`, operator 1.30.2) runs in
`cnpg-system`. An app gets PostgreSQL by declaring a `Cluster` in its own namespace; the data
goes to `openebs-hostpath`:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: db
spec:
  instances: 1
  storage:
    size: 1Gi
```

CloudNativePG creates the `db-app` Secret (user, password, URI) and the `db-rw` Service.

## Object storage (RustFS)

RustFS runs through the [RustFS Operator](https://github.com/rustfs/operator) (chart 0.0.9,
namespace `rustfs-system`, `kubernetes/infra-platform/rustfs-operator`) as the `Tenant rustfs`
(`kubernetes/platform-config/rustfs/tenant.yaml`): `rustfs/rustfs:1.0.7`, one server, 20 GiB on
`openebs-hostpath`. The operator's STS endpoint is off (its certificate would need in-cluster
Service names, outside the local CA's `ai.local.test` constraint) and so is its own console.

| URL | What |
|-----|------|
| `https://s3.ai.local.test` | S3 API (path-style, region `us-east-1`), Service `rustfs-io` |
| `https://rustfs.ai.local.test` | Web console (a browser at `/` is redirected to `/rustfs/console/`), Service `rustfs-console`; log in with `rustfs-admin` and the `secretkey` of `secret/platform/rustfs/admin` |

The Tenant also provisions, declaratively:

| Object | What |
|--------|------|
| Bucket `datasets` | Data for notebooks |
| Policy `datasets-rw` | List, read, write and delete in `datasets` only (ConfigMap `rustfs-datasets-rw`) |
| User `prefect` | Access key `prefect-datasets`, policy `datasets-rw`; the Prefect worker (REQ-011) |

Credentials are generated in OpenBao by the tofu-controller module `rustfs`
(`kubernetes/platform-config/rustfs/tofu`, see "Platform credentials" in [openbao.md](openbao.md))
and read into the cluster by ExternalSecrets:

| Secret (`rustfs`) | Used for | OpenBao |
|-------------------|----------|---------|
| `rustfs-admin` | Tenant admin (`credsSecret`, access key `rustfs-admin`) | `secret/platform/rustfs/admin` |
| `rustfs-prefect` | User `prefect` | `secret/platform/rustfs/prefect` |

```bash
mise exec -- kubectl -n rustfs get secret rustfs-admin -o jsonpath='{.data.accesskey}' | base64 -d; echo
mise exec -- kubectl -n rustfs get secret rustfs-admin -o jsonpath='{.data.secretkey}' | base64 -d; echo
mise exec -- kubectl -n rustfs get tenant rustfs     # STATE Ready
```

The operator needs the keys `accesskey`/`secretkey`, and access keys of at least 8 characters;
the module sets both. To rotate a secret key, increment its `data_json_wo_version` in the module:
ESO picks up the new value within 10 minutes and the operator updates the user.

RustFS sits in `platform-config`, not `infra-platform`, because its Tenant and ExternalSecrets need
the CRDs `infra-platform` installs (RustFS Operator, External Secrets, tofu-controller).

## Git hosting (Gitea)

Gitea 1.27 (chart 12.7.0) runs in namespace `gitea` (`kubernetes/apps/gitea`) at
`https://gitea.ai.local.test`:

- Database: CloudNativePG `Cluster gitea-db` (2 GiB). The owner `app` is created with the
  credentials from OpenBao (`secret/platform/gitea/db`, Secret `gitea-db-credentials`,
  `bootstrap.initdb.secret`); Gitea logs in with the same Secret. No PostgreSQL superuser. No bundled PostgreSQL or Valkey: cache in memory,
  sessions in the database, queues on disk (10 GiB repository volume).
- Admin `gitea_admin`, password generated in OpenBao (`secret/platform/gitea/admin`) and read into
  the Secret `gitea-admin`:

  ```bash
  mise exec -- kubectl -n gitea get secret gitea-admin -o jsonpath='{.data.password}' | base64 -d; echo
  ```

- Git over HTTPS only (SSH is disabled; the Gateway serves HTTP/HTTPS). Self-registration is off.

Three tofu-controller `Terraform` objects (`kubernetes/apps/gitea/terraform.yaml`, chained with
`dependsOn`) set up the credentials, see "Platform credentials" in [openbao.md](openbao.md):
`gitea` (admin and database), `gitea-users` (user `jupyter`, not an admin) and `gitea-token`
(API token `write:repository`, `read:user`, written to `secret/platform/gitea/jupyter`). They
retry every minute until Gitea answers.

## Notebooks (JupyterLab)

Single-user JupyterLab in namespace `jupyter`
(`kubernetes/apps/jupyter`), home on a 10 GiB `openebs-hostpath` volume:

```bash
mise exec -- kubectl -n jupyter get secret jupyter-token -o jsonpath='{.data.token}' | base64 -d; echo
# open https://jupyter.ai.local.test/?token=<token>
```

- **Git**: `git clone https://gitea.ai.local.test/jupyter/<repo>.git` works without a password.
  The project repository `mlops/titanic` (REQ-017: organization `mlops`, private, `jupyter` can
  write, `main` rejects force pushes and deletion) is a one-time copy of this repository from
  GitHub (REQ-022: a migration, not a mirror; later GitHub commits do not reach it), created by the
  tofu-controller module `kubernetes/apps/gitea/tofu-repos`:
  `git clone https://gitea.ai.local.test/mlops/titanic.git`.
  A credential helper reads the Gitea token of the user `jupyter` from OpenBao
  (`ExternalSecret jupyter-git`), and commits are signed as `jupyter <jupyter@ai.local.test>`.
- **TLS**: an init container adds the local CA (from a cert-manager certificate issued by OpenBao)
  to the system bundle; `SSL_CERT_FILE`, `REQUESTS_CA_BUNDLE` and `GIT_SSL_CAINFO` point at it.
  Verification is never disabled.
- **Data** (REQ-004, T-043): JupyterLab has **no S3 access** (no RustFS user, no keys, no S3
  settings); only Prefect loads data into the bucket and the database. Notebooks read the raw
  datasets and write engineered features in the PostgreSQL database `datasets` as the role
  `jupyter`: `SELECT` on schema `titanic`, owner of schema `features`. The password stays in
  OpenBao (`secret/platform/datasets-db/jupyter`, path in `DATASETS_DB_CREDENTIALS_PATH`) and
  is read with hvac; see [datasets-db.md](datasets-db.md#query-from-jupyterlab).

  The keys only live in the notebook's memory. The user can read, write, list and delete in
  `datasets` only; creating other buckets is denied.
- **Theme** (REQ-016): JupyterLab starts with `JupyterLab Dark`. The default comes from
  `kubernetes/apps/jupyter/lab-settings/overrides.json`, mounted as the application settings
  directory (`/opt/conda/share/jupyter/lab/settings`, same path in both images); choosing another
  theme in **Settings > Theme** is saved in your home and wins over the default.
- **Titanic notebook** (REQ-013): `~/titanic/titanic.ipynb`, `~/titanic/titanic_eda.py` and
  `~/titanic/titanic_model.py` are copied into the home when the pod starts, only if they are not there (your edits survive
  restarts; delete a file to get the original back). The notebook reads `titanic.original` and
  `titanic.synthetic` from `datasets-db` as `jupyter` ([datasets-db.md](datasets-db.md)), cleans them
  with `titanic_eda.clean()` (duplicates, invalid target or class, impossible ages and fares,
  imputation of age, fare and port; its docstring lists the rules), runs EDA and plots, writes engineered features to `features.passenger`, trains a random forest through `titanic_model.py` (also trained on synthetic rows
  and tested on real ones) and logs the run and registers the model `titanic-survival` in MLflow
  as the MLflow user `jupyter` ([mlflow.md](mlflow.md)); nothing is saved in the home.
  `titanic_eda.py` and `titanic_model.py` have no notebook or cluster dependency: the training
  flow of the next MLOps step imports them unchanged. Its tests: `bash tests/specs/req-013-titanic-notebook.sh`.
- **OpenBao** (T-020): the pod runs as the ServiceAccount `jupyter` (no Kubernetes API token, only a
  projected token that expires after 1 h) and can read its own secrets under `secret/jupyter/`.
  Write them as `admin` (`bao kv put secret/jupyter/<name> key=value`). The pod has `VAULT_ADDR`,
  `VAULT_CACERT`, `VAULT_ROLE=jupyter` and `VAULT_K8S_TOKEN_PATH`:

  ```python
  %pip install hvac
  import hvac, os
  c = hvac.Client(url=os.environ["VAULT_ADDR"], verify=os.environ["VAULT_CACERT"])
  c.auth.kubernetes.login(os.environ["VAULT_ROLE"], open(os.environ["VAULT_K8S_TOKEN_PATH"]).read())
  c.secrets.kv.v2.read_secret_version("jupyter/demo", mount_point="secret")["data"]["data"]
  ```

  Reading anything outside `secret/jupyter/` (for example `secret/platform/`) and writing are denied.
- **Image and GPU** depend on the GPU mode. One Deployment serves both: OpenTofu writes the values
  to the ConfigMap `flux-system/gpu-settings` and the `apps` layer substitutes `${JUPYTER_IMAGE}`,
  `${JUPYTER_RUNTIME_CLASS}` and `${JUPYTER_GPUS}`:

  | Mode | Image | Runtime class | `nvidia.com/gpu` |
  |------|-------|---------------|------------------|
  | Without GPU | `quay.io/jupyter/scipy-notebook:2026-11-29` | `runc` | `0` |
  | GPU | `quay.io/jupyter/pytorch-notebook:cuda13-pytorch-2.14.1` (PyTorch with CUDA 13) | `nvidia` | `1` (one time-sliced unit) |

  Both images come from [Jupyter Docker Stacks](https://jupyter-docker-stacks.readthedocs.io/en/latest/using/selecting.html); the tags are the variables `jupyter_image` and `jupyter_gpu_image` in `iac/variables.tf`. Check it from a terminal in
  JupyterLab with `nvidia-smi -L`. See [gpu-passthrough.md](gpu-passthrough.md).

## Flows (Prefect)

Prefect runs in namespace `prefect` (`kubernetes/apps/prefect`), UI at
`https://prefect.ai.local.test` (user and password: `bao kv get secret/platform/prefect/admin`).
After `up` it loads `s3://datasets/titanic/titanic.csv`; `titanic-synthetic` generates SDV
synthetic copies on demand (`num_rows`, `seed`). See [prefect.md](prefect.md).
Both flows end by loading the bucket into the PostgreSQL database `datasets`, which JupyterLab
reads as `jupyter` and other applications as `reader` ([datasets-db.md](datasets-db.md)).
