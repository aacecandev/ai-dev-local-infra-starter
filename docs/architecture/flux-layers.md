# Flux repository layout and layer dependencies

Everything that runs in the cluster, except what Talos needs to boot, is declared under
`kubernetes/` and reconciled by Flux from this repository. This document explains why the
directory is split the way it is and in which order Flux applies each part.

## Pattern: layered monorepo

One repository and one cluster. The manifests are grouped into **layers**. A layer is a
directory reconciled by one Flux `Kustomization` in `flux-system`. The layers form a chain
through `dependsOn`, so a layer starts only when the one before it is healthy:

```
FluxInstance (iac/flux.tf)
└── flux-system sync: kubernetes/flux/cluster
    ├── infra-base        kubernetes/infra-base
    │   └── infra-platform    kubernetes/infra-platform      dependsOn: infra-base
    │       └── platform-config   kubernetes/platform-config  dependsOn: infra-platform
    │           └── apps              kubernetes/apps          dependsOn: platform-config
    └── infra-gpu         kubernetes/infra-gpu            (optional, defined in iac/flux.tf)
```

Every layer `Kustomization` sets:

| Field | Value | Why |
|-------|-------|-----|
| `wait` | `true` | The layer is Ready only when every object it applies is healthy. `dependsOn` waits for Ready, so the next layer never starts against half-installed infrastructure. |
| `prune` | `true` | An object removed from Git is removed from the cluster. Git stays the only source of truth. |
| `timeout` | `10m` | Bounds the health wait. A stuck object fails the layer visibly instead of blocking it forever. |
| `retryInterval` | `1m` | A failed layer retries quickly. Most failures here are ordering races that resolve on their own. |
| `interval` | `30m` | Drift correction. Git changes arrive through the source, not this interval. |

The chain lives in `kubernetes/flux/cluster/layers.yaml`.

## The layers

| Layer | Contents | Depends on |
|-------|----------|------------|
| `infra-base` | Cilium, OpenEBS hostpath (default StorageClass), RuntimeClass | — |
| `infra-platform` | Operators and controllers: OpenBao, External Secrets, cert-manager, CloudNativePG, RustFS operator, tofu-controller | `infra-base` (network and storage) |
| `platform-config` | Configuration of those operators: secret stores, certificate issuers, Gateway, RustFS tenant, monitoring stack, Flux Web UI, OpenTofu state encryption | `infra-platform` (CRDs and webhooks) |
| `apps` | Workloads: Gitea, Gitea Actions, Jupyter, Prefect, datasets database, MLflow, Harbor, Homepage, inference API | `platform-config` (stores, issuers, Gateway, storage) |
| `infra-gpu` | NVIDIA device plugin and time slicing | Applied only in GPU mode |

## Why install and configuration are separate layers

`infra-platform` installs operators and their CRDs. `platform-config` creates the custom
resources those CRDs define, for example a `ClusterSecretStore`, a `ClusterIssuer` or a
RustFS `Tenant`.

If both were in one layer, Flux would apply them in one server-side apply. The custom resources
would fail with "no matches for kind" because the CRD does not exist yet, or would be rejected
because the operator's admission webhook is not serving yet. Splitting them means the CRs are
applied only after `infra-platform` is Ready, so the CRDs are established and the webhooks
answer.

The same rule applies one level up: `apps` uses the stores, issuers and Gateway created by
`platform-config`, so it waits for that layer.

## Why Flux is installed by the Flux Operator

Flux itself is not managed from `kubernetes/`. OpenTofu (`iac/flux.tf`) defines the Flux
Operator and a `FluxInstance`. Both are rendered into the Talos machine configuration, so they
exist as soon as the cluster boots.

- The `FluxInstance` declares the Flux version (`2.10.x`), the components, and the sync source:
  this repository at `kubernetes/flux/cluster`.
- There is no `flux bootstrap` and no `gotk-sync.yaml` or `gotk-components.yaml` in Git.
  Upgrading Flux means changing the `FluxInstance`, and the operator rolls it out.
- Flux needs a CNI to run. Cilium is therefore also installed through Talos before Flux, and
  `infra-base` then manages it like any other release.

## The optional GPU layer

`infra-gpu` is not part of `layers.yaml`. In GPU mode, `iac/flux.tf` adds its `Kustomization`
and the `gpu-settings` ConfigMap. The `apps` layer reads Jupyter's runtime class and GPU request
from that ConfigMap through `postBuild.substituteFrom`.

## Adding something new

1. An operator or controller with CRDs goes to `infra-platform`.
2. Custom resources that configure it go to `platform-config`.
3. A workload goes to `apps/<name>/` with its own `kustomization.yaml`.

Never put a CRD and the resources that use it in the same layer.
