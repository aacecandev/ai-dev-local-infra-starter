# ai-dev-local-infra-starter

Developed with **Specification-Driven Development (SDD)**. Specs in [`specs/`](specs/README.md) come before code; standards live in [`CLAUDE.md`](CLAUDE.md).

> **Linux host required.** The environment runs a KVM/libvirt VM, and the optional GPU passthrough
> ships `bind`/`unbind` scripts that edit the host boot configuration (initramfs-tools: Debian/Ubuntu).
> macOS and Windows (including WSL2) are not supported.

## Requirements

- Linux x86_64 with KVM (Intel VT-x / AMD-V), libvirt and QEMU
- Debian/Ubuntu for the optional GPU passthrough (initramfs-tools)
- Memory, CPU and disk: see the reference machine below

## Reference machine

The cluster was created and tested on this host (2026-11-29):

| Component | Value |
|-----------|-------|
| OS | Ubuntu 26.04.1 LTS, kernel 7.0.0-44-generic |
| CPU | Intel Core i9-13900KS (24 cores / 32 threads, VT-x) |
| RAM | 64 GB (61 GiB usable) |
| GPU (passthrough) | NVIDIA GeForce RTX 5080, 16 GB VRAM, PCI `01:00` (GPU + HDMI audio), host driver 620.70.06 |
| GPU (host display) | Intel UHD Graphics 770 (integrated), keeps the desktop working while the RTX 5080 is bound to `vfio-pci` |
| IOMMU | Active (23 IOMMU groups) |
| Virtualization | QEMU 10.2.1, libvirt 12.0.0 |
| VM storage | `/var/lib/libvirt` on a dedicated 130 GB volume |

## GPU: bind and unbind

The GPU is either for the host **or** for the VM, never both. Reserve it before starting the environment and give it back when you are done:

```bash
mise run gpu:status   # read-only: which driver holds the GPU
mise run gpu:bind     # reserve for vfio-pci (sudo), then reboot, then: TF_VAR_gpu_pci_addresses=... mise run up
mise run gpu:unbind   # give back to the host drivers (sudo), then reboot
```

Details, prerequisites and troubleshooting: [docs/guides/gpu-passthrough.md](docs/guides/gpu-passthrough.md).

## Quick start
Prerequisite: mise and the project tools, installed per user (no sudo). See [docs/guides/getting-started.md](docs/guides/getting-started.md).

```bash
mise trust && mise install
mise run pre-commit:install   # git hooks: gitleaks, ruff, shellcheck, yamllint, tofu fmt, renovate config validator
mise run secrets:init    # project age key + local CA, see docs/guides/secrets.md
mise run bao:secrets     # pick an app secret in OpenBao with fzf and print it (docs/guides/openbao.md)
# Dependency updates: Renovate in GitHub Actions (docs/guides/renovate.md)
mise run ca:trust        # trust the local CA on the host (sudo)
./scripts/run.sh setup   # install dependencies for detected stacks
./scripts/run.sh test    # run all tests
./scripts/run.sh help    # list commands
```

## Local cluster

One `tofu apply` creates the VM, bootstraps Talos and installs Cilium and Flux. Flux then
reconciles the rest of the platform from this repository.

```mermaid
flowchart LR
  subgraph host["Host"]
    mise["mise run tofu:apply"] --> tofu["OpenTofu (iac/)"]
    dns["dnsmasq<br/>*.ai.local.test -> 192.168.200.200"]
  end
  tofu -->|libvirt| vm["VM ai-dev-node<br/>192.168.200.10"]
  tofu -->|Talos API| talos["Talos v1.14.7<br/>Kubernetes v1.37.3"]
  vm --- talos
  talos -->|inline manifests, in order| crds["Gateway API CRDs"] --> cilium["Cilium<br/>(CNI, no kube-proxy)"] --> flux["Flux Operator<br/>+ FluxInstance"]
  flux -->|syncs kubernetes/flux/cluster| github[("GitHub")]
  flux --> layers["infra-base -> infra-platform (OpenBao) -> platform-config -> apps<br/>infra-gpu (optional)"]
```

```bash
mise run up                         # secrets, VM, Talos, Cilium, OpenBao bootstrap, Flux, host DNS (~5 min the first time; sudo for DNS)
mise exec -- kubectl get nodes      # ai-dev-node Ready
mise exec -- flux get kustomizations
mise run down                       # delete the VM (asks for confirmation)
```

`mise run up` is idempotent: rerun it after any change. It also syncs Cilium/Flux/OpenBao
inline manifests (`talosctl upgrade-k8s`) when Talos reports changes, and fails if
`tofu plan` is not empty at the end. The `tofu:*` tasks remain for single steps.

| Item | Value |
|------|-------|
| Node | `ai-dev-node`, `192.168.200.10`, 8 vCPU, 24 GiB RAM, 100 GiB disk |
| Network | libvirt NAT `192.168.200.0/24`; `*.ai.local.test` resolves to the Gateway IP `192.168.200.200` |
| Credentials | `.secrets/kubeconfig`, `.secrets/talosconfig` (exported by mise as `KUBECONFIG`, `TALOSCONFIG`) |
| GPU | `TF_VAR_gpu_pci_addresses='["0000:01:00.0","0000:01:00.1"]' mise run up` after `gpu:bind` and a reboot |
| Endpoints | `https://home.ai.local.test` (Homepage: a button for every service), `https://bao.ai.local.test` (OpenBao), `https://rustfs.ai.local.test` (RustFS console), `https://s3.ai.local.test` (S3 API), `https://gitea.ai.local.test` (Gitea), `https://jupyter.ai.local.test` (JupyterLab), `https://prefect.ai.local.test` (Prefect, [guide](docs/guides/prefect.md)), `https://mlflow.ai.local.test` (MLflow, [guide](docs/guides/mlflow.md)), `https://flux.ai.local.test` (Flux Web UI, read-only), `https://harbor.ai.local.test` (Harbor registry), `https://serving.ai.local.test` (Titanic inference API, [guide](docs/guides/serving.md)), `https://grafana.ai.local.test` and `https://prometheus.ai.local.test` (monitoring, [guide](docs/guides/monitoring.md)); HTTP redirects to HTTPS; trust the CA with `mise run ca:trust` |
| Remove | `mise run down` |

Details, Flux layers and troubleshooting: [docs/guides/vm-infrastructure.md](docs/guides/vm-infrastructure.md).
OpenBao (secrets and CA: auto-unseal, self-initialization, admin access): [docs/guides/openbao.md](docs/guides/openbao.md).
Network (address plan, ports, host and in-cluster DNS, Cilium): [docs/guides/network.md](docs/guides/network.md).
CI and releases (Gitea Actions in Kubernetes mode, semantic versioning, Kaniko to Harbor): [docs/guides/gitea-actions.md](docs/guides/gitea-actions.md).
Inference API (deployment without commits, champion switch, how to test it): [docs/guides/serving.md](docs/guides/serving.md).
Monitoring (Prometheus, Grafana, API metrics, prediction log, data drift, how to test it): [docs/guides/monitoring.md](docs/guides/monitoring.md).
Architecture (components, MLOps flow, Flux layers): [docs/architecture/](docs/architecture/). Inference API reference: [docs/api/inference-api.md](docs/api/inference-api.md).

## Workflow
1. Write an EARS requirement in `specs/requirements.md`
2. Update `specs/design.md` and `specs/tasks.md`
3. Add a spec test in `tests/specs/`
4. Implement in `src/`, run `./scripts/run.sh test` until green

## Layout
`iac/` OpenTofu (libvirt VM, Talos, Cilium, Flux) · `kubernetes/` Flux layers · `images/` container images · `tests/` specs · `specs/` specifications · `docs/` documentation · `scripts/` automation
