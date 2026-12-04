# REQ-001 / T-006 — Flux Operator and its FluxInstance ride in the machine config
# as inline manifests after Cilium (talos.tf): Flux needs a CNI to run. The
# operator installs Flux and keeps it synced with kubernetes/flux/cluster.
# The repository is public, so the GitRepository needs no credentials.
locals {
  flux_operator_version = "v0.64.0"

  flux_instance = {
    apiVersion = "fluxcd.controlplane.io/v1"
    kind       = "FluxInstance"
    metadata   = { name = "flux", namespace = "flux-system" }
    spec = {
      distribution = { version = "2.10.x", registry = "ghcr.io/fluxcd" } # flux2 in mise.toml
      components   = ["source-controller", "kustomize-controller", "helm-controller", "notification-controller"]
      cluster      = { type = "kubernetes" }
      sync = {
        kind = "GitRepository"
        url  = var.flux_repository_url
        ref  = var.flux_ref
        path = "kubernetes/flux/cluster"
      }
    }
  }

  # Talos applies inline manifests in order and retries a failing one, so the
  # FluxInstance goes through once the operator has created its CRD.
  # REQ-007 / T-022 — The infra-gpu layer only exists in GPU mode, so it is declared here
  # instead of kubernetes/flux/cluster/layers.yaml. Its content (device plugin, time
  # slicing) lives in kubernetes/infra-gpu; GPU_REPLICAS is substituted by Flux.
  flux_gpu_layer = {
    apiVersion = "kustomize.toolkit.fluxcd.io/v1"
    kind       = "Kustomization"
    metadata   = { name = "infra-gpu", namespace = "flux-system" }
    spec = {
      dependsOn     = [{ name = "infra-base" }]
      interval      = "30m"
      retryInterval = "1m"
      timeout       = "10m"
      path          = "./kubernetes/infra-gpu"
      prune         = true
      wait          = true
      sourceRef     = { kind = "GitRepository", name = "flux-system" }
      postBuild     = { substitute = { GPU_REPLICAS = tostring(var.gpu_time_slices) } }
    }
  }

  # REQ-007 / T-026 — Values the apps layer substitutes into Jupyter (postBuild.substituteFrom).
  flux_gpu_settings = {
    apiVersion = "v1"
    kind       = "ConfigMap"
    metadata   = { name = "gpu-settings", namespace = "flux-system" }
    data = {
      JUPYTER_RUNTIME_CLASS = local.gpu_enabled ? "nvidia" : "runc"
      JUPYTER_GPUS          = local.gpu_enabled ? "1" : "0"
      # Jupyter Docker Stacks: CUDA build of pytorch-notebook with a GPU, scipy-notebook without.
      JUPYTER_IMAGE = local.gpu_enabled ? "quay.io/jupyter/pytorch-notebook:cuda13-pytorch-2.14.1" : "quay.io/jupyter/scipy-notebook:2026-11-29"
    }
  }

  flux_manifests = concat([
    { name = "flux-operator", contents = data.http.flux_operator.response_body },
    { name = "flux-instance", contents = yamlencode(local.flux_instance) },
    { name = "flux-gpu-settings", contents = yamlencode(local.flux_gpu_settings) },
    ], local.gpu_enabled ? [
    { name = "flux-infra-gpu", contents = yamlencode(local.flux_gpu_layer) },
  ] : [])
}

# Namespace flux-system, the operator CRDs, RBAC and deployment.
data "http" "flux_operator" {
  url = "https://github.com/controlplaneio-fluxcd/flux-operator/releases/download/${local.flux_operator_version}/install.yaml"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Could not download the Flux Operator ${local.flux_operator_version} install manifest."
    }
  }
}
