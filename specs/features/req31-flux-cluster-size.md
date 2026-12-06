# Flux controllers sized for dependency chains (REQ-031)

Branch `feature/REQ-031-flux-cluster-size`; delivery `single-pr`; runner `mise exec -- tofu test` in `iac/`.

## Specs

- **S1** (translated) "yes, implement it as an SDD feature": the `FluxInstance` gets `spec.cluster.size = "medium"`, the one item of a pasted generic Flux tuning guide that applies to this cluster (L2).
- **S2** Nothing else of the FluxInstance changes (type, components, distribution, sync).

## Tasks

| ID | Specs | Task | Route | Status | Commit |
|----|-------|------|-------|--------|--------|
| T-086 | S1, S2 | `cluster.size = "medium"` in `iac/flux.tf`; tofu test; REQ-031; flux-layers doc | inline | done | |

## Log

- **L1** (translated) "yes, implement it as an SDD feature", answering the proposal to set `size = "medium"` in the `FluxInstance`.
- **L2** The pasted guide (controller concurrency and resources, in-memory `/tmp`, Helm cache, artifact PVC, trimming controllers, webhooks, splitting Kustomizations, image automation) was checked against the repository: Kustomizations are already one per application (REQ-029), image automation is not installed, GitHub webhooks cannot reach the cluster behind the libvirt NAT, and the rest targets hundreds of applications (15 Kustomizations here). Flux Operator docs (`docs/api/v1/fluxinstance.md`, "Cluster size"): `medium` sets kustomize-controller and helm-controller to concurrency 10, CPU limit 2000m, memory limit 1Gi and dependency requeue 5s; source-controller caches artifacts in every size.
- **L3** RED: `iac/tests/flux.tftest.hcl` `flux_after_cilium` failed on the new REQ-031 assertion; GREEN after the change, `tofu test` 16 passed. The time saved on a new cluster is not measured: it shows on the next `mise run up` from scratch.
