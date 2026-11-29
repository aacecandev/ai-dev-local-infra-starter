# Design

## Overview
A single command (`mise run up`, T-007; today `mise run tofu:apply`) provisions a local Kubernetes environment for AI development: one QEMU/KVM VM running Talos Linux v1.14.7 with Kubernetes v1.37.3, created by OpenTofu, then configured declaratively by Flux from this GitHub repository.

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
├── SOPS + age (private key on host): OpenBao unseal key, root token, local CA key
├── host trust store: local CA certificate (installed by a mise task)
└── systemd-resolved split DNS: ~ai.local.test -> libvirt dnsmasq

VM: Talos single node (Cilium CNI, no kube-proxy)
└── Flux (GitRepository: GitHub, kubernetes/flux/cluster)
    ├── infra-base        Cilium LB IPAM pool + L2 policy, OpenEBS hostpath,           REQ-002
    │                     cert-manager + local CA, wildcard cert on Gateway            REQ-008
    ├── infra-gpu         NVIDIA device plugin (time slicing) [optional]  <- infra-base  REQ-007
    ├── infra-platform    OpenBao, External Secrets, CNPG operator, RustFS  <- infra-base  REQ-003
    ├── platform-config   OpenBao auth/policies, ClusterSecretStore, buckets, DBs  <- infra-platform
    └── apps              Gitea (CNPG Postgres), JupyterLab  <- platform-config        REQ-003..006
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
| cert-manager | infra-base | Local CA `ClusterIssuer`, wildcard certificate for the Gateway | REQ-008 |
| NVIDIA device plugin | infra-gpu | Time-sliced GPU | REQ-007 |
| OpenBao | infra-platform | Secrets; auto-unsealed from SOPS-encrypted key | REQ-003, REQ-005 |
| External Secrets Operator | infra-platform | Sync OpenBao secrets into Kubernetes Secrets | REQ-004..006 |
| CloudNativePG operator | infra-platform | Postgres clusters (Gitea DB) | REQ-003 |
| RustFS | infra-platform | S3 object storage; data bucket | REQ-003, REQ-004 |
| Gitea | apps | Git hosting; Postgres via CNPG | REQ-003, REQ-006 |
| JupyterLab | apps | Single-user notebooks with S3, OpenBao, Gitea and GPU access | REQ-003..007 |

## Data Model
| Data | Store | Notes |
|------|-------|-------|
| Datasets and artifacts | RustFS bucket `data` | Accessed from Jupyter via S3 SDK |
| Git repositories | Gitea (PVC) + CNPG Postgres | |
| Secrets | OpenBao (PVC) | Unseal key and root token on host, SOPS+age-encrypted |
| Notebooks | Jupyter PVC | |

## Interfaces
| Endpoint | Purpose |
|----------|---------|
| `https://gitea.ai.local.test` | Gitea UI and Git over HTTP |
| `https://jupyter.ai.local.test` | JupyterLab |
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
| 2026-11-29 | OpenBao auto-init/unseal: mise generates unseal key and root token, stored SOPS+age-encrypted outside Git; project-specific age key in git-ignored `.secrets/age.key` | Satisfies REQ-001 "no manual steps" while keeping secrets out of Git | Dev mode (non-persistent); documented manual unseal |
| 2026-11-29 | Single-user JupyterLab (Deployment + ServiceAccount); requests a time-sliced GPU when REQ-007 is enabled | Local single-user environment; GPU shareable with future workloads (vLLM) | JupyterHub (not needed) |
| 2026-11-29 | GPU stack (when REQ-007 enabled): Talos Image Factory schematic with NVIDIA extensions (`nvidia-open-gpu-kernel-modules-production`, `nvidia-container-toolkit-production`; updated 2026-11-29: open modules, since Blackwell/RTX 50xx is not supported by the proprietary `nonfree-kmod-nvidia`) + NVIDIA device plugin with time-slicing config | Talos requires GPU drivers as system extensions; time slicing shares one GPU across pods | Full NVIDIA GPU Operator with driver and toolkit disabled (more components for the same result) |
| 2026-11-29 | Secret delivery: External Secrets Operator (OpenBao `ClusterSecretStore`, Kubernetes auth) syncs RustFS keys, Gitea token and DB credentials into Secrets; Jupyter also authenticates directly to OpenBao with its ServiceAccount for in-notebook access | Standard tools (S3 SDKs, git) read env/files; direct access covers REQ-005 | Kubernetes auth only with OpenBao Agent sidecar |
| 2026-11-29 | TLS from the MVP: cert-manager with a local CA (key SOPS+age-encrypted, generated by mise), wildcard `*.ai.local.test` on the Gateway; CA trusted by the host and mounted into Jupyter | Avoid plaintext credentials for git and S3 clients | HTTP only in MVP |
| 2026-11-29 | Project-specific age key and local CA in git-ignored `.secrets/`; env (`SECRETS_DIR`, `SOPS_AGE_KEY_FILE`, `CA_DOMAIN`) in `mise.toml`; CA name-constrained to `ai.local.test` | Isolation from the user's global SOPS setup; trusting the CA cannot affect other domains | Reuse `~/.config/sops/age/keys.txt` |
| 2026-11-29 | GPU bind/unbind at boot via initramfs `init-top` script setting `driver_override=vfio-pci` (Debian/Ubuntu initramfs-tools); bind is a manual pre-step, `up` only checks state; Linux hosts only | Module load order cannot keep `nvidia` off the GPU; binding needs sudo and a reboot, so it cannot run inside `up` | Runtime unbind via sysfs (fails while the host uses the GPU); softdep/blacklist rules |
