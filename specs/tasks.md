# Tasks

Atomic, sequenced tasks. Each references a requirement and ends with a passing spec test.
GPU tasks are opt-in (REQ-007); when enabled, host VFIO binding (T-003) must complete before OpenTofu creates the VM.

| ID | Requirement | Task | Depends on | Status | Commit |
|----|-------------|------|------------|--------|--------|
| T-001 | REQ-001 | mise toolchain: pin opentofu, talosctl, kubectl, flux, sops, age, helm in `mise.toml` | - | done | 1d86fbc |
| T-002 | REQ-001, REQ-008 | mise task `secrets:init`: generate age key (if missing), local CA, SOPS config | T-001 | done | c3513ee |
| T-003 | REQ-007 | [opt-in] mise tasks `gpu:bind` / `gpu:unbind` / `gpu:status`: IOMMU/VFIO host checks, bind GPU to `vfio-pci` at boot and release it + `docs/guides/gpu-passthrough.md` | T-001 | done | db7c776 |
| T-004 | REQ-001, REQ-007 | OpenTofu libvirt: network with dnsmasq (`ai.local.test`), Talos image volume (Image Factory schematic, NVIDIA extensions when GPU enabled), VM with optional GPU `hostdev` | T-001, T-003 (if GPU) | done | 84711e2, ec691d0, fdabcc8, 4b894b1, 38bd69f (PR #1) |
| T-005 | REQ-001 | OpenTofu talos: machine config (CNI none, single node schedulable), bootstrap, write kubeconfig/talosconfig | T-004 | done | 0979b92, 2f3da63, 882d7cb (PR #1) |
| T-006 | REQ-001 | Flux Operator + `FluxInstance` as Talos inline manifests after Cilium, syncing `kubernetes/flux/cluster` from the public GitHub repository; layered Kustomizations with `dependsOn` skeleton | T-009 | done | 41ec19d (PR #1) |
| T-007 | REQ-001 | mise tasks `up` / `down` orchestrating T-002 → `gpu:status` check (if GPU) → T-004..T-006; idempotency check (empty plan on rerun) | T-006 | done | 40a9893 |
| T-008 | REQ-001 | mise task `dns:host`: systemd-resolved split DNS for `~ai.local.test` | T-004 | done | 5afca78, 67420f3 |
| T-009 | REQ-002 | Cilium (kube-proxy replacement, L2 announcements, Gateway API) + Gateway API CRDs as Talos inline manifests, rendered by OpenTofu (`helm_template`); runs before Flux, which needs a CNI | T-005 | done | 039bf06, 4b894b1, 69d87a6 (PR #1) |
| T-010 | REQ-002 | infra-base: OpenEBS hostpath as default StorageClass | T-006 | done | 97947cf (PR #3) |
| T-011 | REQ-008, REQ-009 | cert-manager (infra-platform) + Vault `ClusterIssuer` on the OpenBao PKI, wildcard cert, HTTPS Gateway + HTTP redirect (platform-config) | T-013, T-014 | done | 213096b |
| T-012 | REQ-008 | mise task `ca:trust`: install local CA in host trust store | T-002 | done | 7a5f95f |
| T-013 | REQ-003, REQ-009 | infra-platform: OpenBao (persistent, static seal, self-init: Kubernetes auth, KV v2, PKI with the local CA, `ai-local-test` role, policies); `secrets:init` generates the unseal key; OpenTofu ships unseal key + CA as a Talos inline Secret | T-010, T-002 | done | baad649, 514192b, 2b63882, a303c06, 07babb7, 1e390bd (PR #4); REQ-009 criterion 3 verified in T-014 |
| T-014 | REQ-003 | infra-platform: External Secrets Operator + OpenBao `ClusterSecretStore` (Kubernetes auth) | T-013 | done | d0942f6 |
| T-015 | REQ-003 | infra-platform: CloudNativePG operator | T-010 | done | 6a6c9be |
| T-016 | REQ-003 | platform-config: RustFS (installed: standalone, generated root credentials, `s3.`/`rustfs.ai.local.test`); root credentials copied to OpenBao (`secret/platform/rustfs/root`, PushSecret); pending: declarative `data` bucket + access keys/policy (`mc` Job vs `aminueza/minio` provider), pushed to OpenBao the same way | T-014 | in progress | 29b8950 |
| T-017 | REQ-003 | apps: Gitea with CNPG Postgres; admin/DB credentials and the `jupyter` user API token (Job) copied to OpenBao | T-014, T-015 | done | 0ec1559, 4baef05, aacac95, 78214b1 |
| T-018 | REQ-003 | apps: single-user JupyterLab (Deployment, ServiceAccount, PVC, HTTPRoute, local CA mounted) | T-011 | done | d00fbac, e964d73 |
| T-019 | REQ-004 | Jupyter ↔ RustFS: ExternalSecret with S3 credentials as env | T-016, T-018 | todo | postponed with the RustFS bucket (T-016) |
| T-020 | REQ-005 | Jupyter ↔ OpenBao: Kubernetes auth role + policy scoped to Jupyter path | T-013, T-018 | todo | |
| T-021 | REQ-006 | Jupyter ↔ Gitea: ExternalSecret with token + git credential helper | T-017, T-018 | done | d00fbac (token via credential helper) |
| T-022 | REQ-007 | [opt-in] infra-gpu: NVIDIA device plugin with time slicing; layer declared by OpenTofu only in GPU mode | T-004 | done | e76e594, ffde7d4, 8d3e1c8, 2298a55 (PR #13) |
| T-023 | REQ-002 | infra-base: Cilium `CiliumLoadBalancerIPPool` (`.200`-`.250` of the libvirt network) and `CiliumL2AnnouncementPolicy` (need Cilium CRDs, so after T-009) | T-006, T-009 | done | 29abc01 (PR #2) |
| T-024 | REQ-002 | [research] Expandable volumes: evaluate OpenEBS LVM LocalPV on a second VM disk (how to create the volume group on Talos 1.14 without LVM tools, chart `lvm-localpv`, `allowVolumeExpansion`); compare with XFS quotas on `openebs-hostpath`. Output: recommendation in `specs/design.md` | T-010 | todo | |
| T-025 | REQ-007, REQ-001 | GPU VM boots with UEFI (OVMF) instead of SeaBIOS (large GPU BAR); `up` checks OVMF and waits for the API server and node registration before `kubectl wait` | T-004, T-007 | done | 39f2326, 9841981 |
| T-026 | REQ-007, REQ-003 | [opt-in] JupyterLab requests `nvidia.com/gpu` with the `nvidia` RuntimeClass in GPU mode (one Deployment; values from the OpenTofu `gpu-settings` ConfigMap) | T-022, T-018 | done | 7824031 |
