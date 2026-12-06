# ai-dev-local-infra-starter

A local lab environment for end-to-end machine learning projects. One command (`mise run up`)
creates a single-node Kubernetes cluster in a VM and deploys the whole platform from Git: data
storage, notebooks, orchestration, experiment tracking, CI/CD, model serving and monitoring.
Everything is declared as code (OpenTofu, Flux) and follows DevOps and MLOps practices:
GitOps, automated releases with semantic versioning, a model registry, and monitored inference.

The main value is the environment itself: a test bed with current, in-demand technologies
(Kubernetes, GitOps, MLflow, Prefect, Prometheus, ...) that is provisioned automatically and can
be rebuilt from scratch at any time. The Titanic use case below is only an example of one MLOps
lifecycle running on it; replace it with your own project.

## Table of contents

- [Use case: Titanic, end to end](#use-case-titanic-end-to-end)
- [Technologies](#technologies)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Repository structure](#repository-structure)
- [Documentation](#documentation)
- [Contributing](#contributing)

## Use case: Titanic, end to end

As an example, the platform runs a simple use case, survival prediction on the Titanic dataset,
through four phases. It shows one way to implement an MLOps lifecycle on the platform; it is not
the goal of the project. Full flow: [docs/architecture/mlops-flow.md](docs/architecture/mlops-flow.md).

| Phase | What happens | Technologies |
|-------|--------------|--------------|
| Data engineering | A pinned Titanic CSV is ingested into object storage, optionally extended with synthetic rows (TVAE), and loaded into PostgreSQL (`titanic.original`, `titanic.joined`) | Prefect, RustFS (S3), CloudNativePG (PostgreSQL) |
| Data science | Exploration in notebooks and a training flow that evaluates every model on a fixed real test set; runs and models are logged, and the best ROC AUC becomes the `@champion` | JupyterLab, scikit-learn, MLflow (tracking and registry) |
| DevOps | A push to `main` in Gitea computes a semantic version, tags it, builds the serving image and pushes it to the registry; Flux deploys it without manual commits | Gitea Actions, Kaniko, Harbor, Flux |
| MLOps | The inference API serves the `@champion` model, switches when a new champion appears, logs predictions and reports metrics and data drift | FastAPI inference API, Evidently (drift flow in Prefect), Prometheus, Grafana |

## Technologies

| Layer | Technologies |
|-------|--------------|
| Infrastructure | KVM/libvirt VM, OpenTofu, Talos Linux, Kubernetes |
| Networking | Cilium (CNI, Gateway API, LoadBalancer IPs), host dnsmasq for `*.ai.local.test` |
| GitOps | Flux Operator, FluxInstance, ResourceSets, Flux Web UI, tofu-controller |
| Secrets and TLS | OpenBao (secrets and local CA), External Secrets, cert-manager, SOPS/age |
| Storage | OpenEBS (local persistent volumes) |
| Data | RustFS (S3), CloudNativePG |
| ML | JupyterLab, Prefect, MLflow, scikit-learn, Evidently |
| CI/CD | Gitea, Gitea Actions, Kaniko, Harbor, Renovate (GitHub Actions) |
| Observability | Prometheus, Grafana, Homepage dashboard |
| Tooling | mise, pre-commit (gitleaks, ruff, shellcheck, yamllint, tofu fmt) |
| Optional | NVIDIA GPU passthrough to the VM |

Component placement: [docs/architecture/components.md](docs/architecture/components.md).

## Requirements

> **Linux host required.** The environment runs a KVM/libvirt VM, and the optional GPU passthrough
> ships `bind`/`unbind` scripts that edit the host boot configuration (initramfs-tools: Debian/Ubuntu).
> macOS and Windows (including WSL2) are not supported.

### Hardware

- x86_64 CPU with virtualization (Intel VT-x / AMD-V); the VM uses 8 vCPU
- RAM for a 24 GiB VM plus the host (64 GB tested). The full platform with the Titanic use case
  uses about half of the VM's 24 GiB, which leaves room for your own workloads
- 100 GiB free disk for the VM under `/var/lib/libvirt`
- Optional: an NVIDIA GPU with IOMMU enabled and a second GPU for the host display

Reference machine (tested 2026-11-29):

| Component | Value |
|-----------|-------|
| OS | Ubuntu 26.04.1 LTS, kernel 7.0.0-44-generic |
| CPU | Intel Core i9-13900KS (24 cores / 32 threads, VT-x) |
| RAM | 64 GB (61 GiB usable) |
| GPU (passthrough) | NVIDIA GeForce RTX 5080, 16 GB VRAM, PCI `01:00` (GPU + HDMI audio), host driver 620.70.06 |
| GPU (host display) | Intel UHD Graphics 770 (integrated) |
| IOMMU | Active (23 IOMMU groups) |
| VM storage | `/var/lib/libvirt` on a dedicated 130 GB volume |

### Software

- Linux with KVM, QEMU and libvirt (tested: QEMU 10.2.1, libvirt 12.0.0)
- [mise](https://mise.jdx.dev): installs every other tool per user, pinned in `mise.toml`
  (OpenTofu, talosctl, kubectl, flux, helm, sops, age, ...)
- `sudo` for host DNS, trusting the local CA and the optional GPU bind
- Debian/Ubuntu (initramfs-tools) only for the optional GPU passthrough

Setup details: [docs/guides/getting-started.md](docs/guides/getting-started.md).

## Quick start

Start by forking this repository. Components, services, secrets and files reach the cluster
through Flux CD, which reads them from a Git repository: to add or change anything, Flux must read
your fork. Point the repository URL at your fork (it must be public) in two files, then commit
and push before the first `mise run up`:

- `iac/variables.tf`, default of `flux_repository_url`: the repository the FluxInstance syncs.
  Every Flux `GitRepository` reference in `kubernetes/` uses that source (`flux-system`).
- `kubernetes/apps/gitea/tofu-repos/main.tf`, `migration_clone_address`: the repository copied
  into Gitea as `mlops/titanic` for the release pipeline.

```bash
git grep -l 'github.com/aacecandev/ai-dev-local-infra-starter' -- iac/variables.tf kubernetes/apps/gitea/tofu-repos/main.tf \
  | xargs sed -i 's|github.com/aacecandev/|github.com/<your-user>/|'
```

To test a branch before merging it, set `flux_ref` (default `refs/heads/main`), for example
`TF_VAR_flux_ref=refs/heads/my-branch mise run up`.

Next, decide whether the cluster gets a GPU. The GPU is either for the host or for the VM, never
both, and reserving it needs a reboot before `mise run up`:

```bash
mise run gpu:status   # read-only: which driver holds the GPU
mise run gpu:bind     # reserve it for vfio-pci (sudo), then reboot
# after the reboot, use this instead of the plain `mise run up` below:
TF_VAR_gpu_pci_addresses='["0000:01:00.0","0000:01:00.1"]' mise run up
mise run gpu:unbind   # when done: give it back to the host (sudo), then reboot
```

Without a GPU, skip this step. Details: [docs/guides/gpu-passthrough.md](docs/guides/gpu-passthrough.md).

Then create the environment:

```bash
mise trust && mise install
mise run pre-commit:install   # git hooks
mise run secrets:init         # project age key + local CA
mise run ca:trust             # trust the local CA on the host (sudo)
mise run up                   # VM, Talos, Cilium, OpenBao, Flux, host DNS (~15 min the first time)
mise exec -- kubectl get nodes
```

After about 15 minutes, once every component is installed, open `https://home.ai.local.test` (Homepage): it has a button for every service. `mise run up` is
idempotent; rerun it after any change. `mise run stop` shuts the VM down and keeps its data
(OpenBao secrets included); `mise run start` brings it back. `mise run down` deletes the VM and
its data.

## Repository structure

```text
.
├── iac/                    # OpenTofu: libvirt VM, Talos, Cilium, OpenBao bootstrap, Flux
├── kubernetes/             # Flux GitOps manifests, applied in layers
│   ├── flux/cluster/       #   entry point synced by the FluxInstance
│   ├── infra-base/         #   Cilium, OpenEBS, runtime class
│   ├── infra-platform/     #   cert-manager, CloudNativePG, External Secrets, OpenBao,
│   │                       #   RustFS operator, tofu-controller
│   ├── platform-config/    #   secret stores, Flux Web UI, Gateway, monitoring, RustFS,
│   │                       #   OpenTofu (OpenBao configuration)
│   ├── infra-gpu/          #   optional NVIDIA runtime
│   └── apps/               #   datasets-db, Gitea, Gitea Actions, Harbor, Homepage, JupyterLab,
│                           #   MLflow, Prefect, serving, titanic-code
├── images/serving/         # inference API (FastAPI) container image and its tests
├── scripts/                # host automation behind the mise tasks (up, down, DNS, CA, GPU, ...)
├── .gitea/workflows/       # release pipeline run by Gitea Actions (semver tag, Kaniko build)
├── .github/workflows/      # Renovate dependency updates
├── specs/                  # SDD specifications: requirements (EARS), design, tasks, features
├── tests/specs/            # spec compliance tests
├── docs/                   # architecture, guides, runbooks, API reference, experiments
├── mise.toml               # pinned tools and tasks
└── CLAUDE.md               # development standards
```

## Documentation

### Architecture diagrams

- [Components](docs/architecture/components.md): hardware, software and cross-cutting services
- [MLOps flow](docs/architecture/mlops-flow.md): from raw data to a served, monitored prediction
- [Flux layers](docs/architecture/flux-layers.md): reconciliation order of the platform

### Runbooks

- [Create from scratch](docs/runbooks/create-from-scratch.md)
- [Teardown](docs/runbooks/teardown.md)

### Deployment guides

Create, configure and remove the environment.

- [Getting started](docs/guides/getting-started.md): host tools with mise
- [VM infrastructure](docs/guides/vm-infrastructure.md): VM, Talos, Flux layers
- [Network](docs/guides/network.md): address plan, ports, DNS, Cilium
- [Secrets](docs/guides/secrets.md): project age key and local CA
- [OpenBao](docs/guides/openbao.md): auto-unseal, initialization, admin access
- [GPU passthrough](docs/guides/gpu-passthrough.md): reserve the GPU for the VM
- [Renovate](docs/guides/renovate.md): dependency updates

### Operation guides

Extend and run the platform from your fork.

| Topic | Guides |
|-------|--------|
| Platform | [Add a service](docs/guides/add-service.md) · [Troubleshoot Flux](docs/guides/troubleshoot-flux.md) |
| Secrets and data | [Create a secret](docs/guides/create-secret.md) · [Create a bucket](docs/guides/create-bucket.md) · [Create a database](docs/guides/create-database.md) · [Datasets database](docs/guides/datasets-db.md) |
| Code and CI/CD | [Create a Gitea repository](docs/guides/create-gitea-repository.md) · [Create a Gitea workflow](docs/guides/create-gitea-workflow.md) · [Publish images to Harbor](docs/guides/publish-images-harbor.md) · [Gitea Actions](docs/guides/gitea-actions.md) |
| ML | [Add a Jupyter notebook](docs/guides/add-jupyter-notebook.md) · [Add a Prefect flow](docs/guides/add-prefect-flow.md) · [Prefect](docs/guides/prefect.md) · [MLflow](docs/guides/mlflow.md) |
| Serving and monitoring | [Serving](docs/guides/serving.md) · [Inference API reference](docs/api/inference-api.md) · [Monitoring](docs/guides/monitoring.md) · [Dashboards and alerts](docs/guides/add-dashboards-alerts.md) |

## Contributing

The project follows **Specification-Driven Development (SDD)**: specs in
[`specs/`](specs/README.md) come before code; standards live in [`CLAUDE.md`](CLAUDE.md).

1. Write an EARS requirement in `specs/requirements.md`
2. Update `specs/design.md` and `specs/tasks.md`
3. Add a spec test in `tests/specs/`
4. Implement, then run `./scripts/run.sh test` until green

Layout: `iac/` OpenTofu · `kubernetes/` Flux layers · `images/` container images ·
`tests/` specs · `specs/` specifications · `docs/` documentation · `scripts/` automation
