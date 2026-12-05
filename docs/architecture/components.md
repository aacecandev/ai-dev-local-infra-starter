# Hardware and software components

The whole platform runs on one workstation: OpenTofu creates one Talos VM under libvirt, and
Flux installs everything else into its single-node Kubernetes cluster. Layer order and
dependencies: [flux-layers.md](flux-layers.md). Network details: [docs/guides/network.md](../guides/network.md).

## Diagram

```mermaid
flowchart TB
  subgraph host["Host workstation (Linux, KVM)"]
    direction TB
    cpu["CPU with VT-x / AMD-V<br/>RAM, disk"]
    gpu["NVIDIA GPU (optional)<br/>bound to vfio-pci"]
    tools["mise toolchain<br/>OpenTofu, talosctl, kubectl, flux, sops"]
    secrets[".secrets/<br/>kubeconfig, talosconfig, age key"]
    dnsmasq["libvirt NAT ai-dev 192.168.200.0/24<br/>dnsmasq: *.ai.local.test -> 192.168.200.200"]
    browser["Browser, curl<br/>trusts the local CA"]
  end

  subgraph vm["VM ai-dev-node 192.168.200.10 (QEMU/KVM, 8 vCPU, 24 GiB, 100 GiB)"]
    direction TB
    talos["Talos Linux v1.14.7<br/>Kubernetes v1.37.3, single node"]

    subgraph base["infra-base"]
      cilium["Cilium<br/>CNI, LB IPAM, Gateway API"]
      openebs["OpenEBS hostpath<br/>default StorageClass"]
    end

    subgraph platform["infra-platform and platform-config"]
      bao["OpenBao<br/>secrets, CA"]
      eso["External Secrets"]
      certm["cert-manager"]
      cnpg["CloudNativePG"]
      rustfs["RustFS (S3)<br/>datasets, MLflow, Harbor buckets"]
      tofuctl["tofu-controller<br/>OpenTofu in-cluster"]
      mon["Prometheus, Alertmanager, Grafana"]
      gw["Gateway 192.168.200.200<br/>HTTPS *.ai.local.test"]
      fluxweb["Flux Web UI"]
    end

    subgraph apps["Applications"]
      gitea["Gitea + Gitea Actions runner"]
      harbor["Harbor registry"]
      jupyter["JupyterLab"]
      prefect["Prefect server + worker"]
      dsdb[("datasets-db<br/>PostgreSQL")]
      mlflow["MLflow tracking + registry"]
      serving["Inference API"]
      homepage["Homepage"]
    end

    gpuplugin["infra-gpu (optional)<br/>NVIDIA device plugin, time slicing"]
  end

  github[("GitHub<br/>this repository")]

  tools -->|"libvirt, Talos API"| vm
  gpu -.->|"PCI passthrough"| gpuplugin
  gpuplugin -.-> jupyter
  talos --> base --> platform --> apps
  github -->|"Flux sync"| talos
  browser --> dnsmasq --> gw
  gw --> apps
  bao --> eso --> apps
  certm --> gw
  cnpg --> dsdb
  openebs --> dsdb
  rustfs --> mlflow
  rustfs --> harbor
  mon --> serving
  tofuctl --> bao
```

## Hardware

| Component | Value | Defined in |
|-----------|-------|------------|
| Host | Linux workstation with KVM enabled; runs libvirt, QEMU and the mise toolchain | `iac/`, `mise.toml` |
| VM | `ai-dev-node`: 8 vCPU, 24 GiB RAM, 100 GiB disk | `iac/variables.tf` (`vcpus`, `memory_mib`, `disk_gib`) |
| Network | libvirt NAT `ai-dev` `192.168.200.0/24`; node `.10`; Gateway `.200`; host DNS for `*.ai.local.test` | `iac/network.tf` |
| GPU (optional) | NVIDIA GPU passed through with VFIO (`gpu_pci_addresses`), shared by time slicing (4 slices by default) | `iac/variables.tf`, `kubernetes/infra-gpu/` |

Without a GPU the platform runs on CPU only; Jupyter then uses the CPU image.

## Software

| Layer | Component | Role | Requirement |
|-------|-----------|------|-------------|
| Host | OpenTofu, talosctl, kubectl, flux, sops, age (mise) | Create and manage the VM and the cluster | REQ-001 |
| Node | Talos Linux, Kubernetes | Immutable OS and the cluster | REQ-001 |
| Talos inline manifests | Gateway API CRDs, Cilium, Flux Operator + FluxInstance | What must exist before Flux can run | REQ-001, REQ-002 |
| `infra-base` | Cilium, OpenEBS hostpath | Network, load balancer IPs, Gateway, storage | REQ-002 |
| `infra-platform` | OpenBao, External Secrets, cert-manager, CloudNativePG, RustFS operator, tofu-controller | Secrets, certificates, databases, object storage, in-cluster OpenTofu | REQ-003, REQ-008..010 |
| `platform-config` | Secret stores, issuers, Gateway, RustFS tenant, monitoring stack, Flux Web UI | Configuration of the operators | REQ-008, REQ-015, REQ-026 |
| Applications | Gitea, Gitea Actions, Harbor | Source code, CI, container registry | REQ-003, REQ-022..024 |
| Applications | JupyterLab, Prefect, datasets-db, MLflow | Exploration, pipelines, data, experiments and model registry | REQ-003, REQ-011..014, REQ-021 |
| Applications | Inference API | Serves the champion model | REQ-025, REQ-027 |
| Applications | Homepage | One button per exposed service | REQ-018 |
| `infra-gpu` | NVIDIA device plugin, time slicing | GPU for Jupyter (optional) | REQ-007 |

## Cross-cutting services

- **Secrets**: OpenTofu (on the host or through tofu-controller) generates every credential into
  OpenBao; External Secrets copies them into Kubernetes Secrets. No credential is stored in Git
  (REQ-010).
- **TLS**: OpenBao is the certificate authority; cert-manager issues the Gateway certificate for
  `*.ai.local.test` (REQ-008). `mise run ca:trust` makes the host trust it.
- **Storage**: OpenEBS hostpath volumes on the VM disk for databases and Prometheus; RustFS
  buckets for datasets, MLflow artifacts and Harbor images.
- **Ingress**: one Gateway (`192.168.200.200`, announced by Cilium) with an HTTPRoute per service.
