# REQ-001 / T-006 — Flux Operator and its FluxInstance ride in the machine config
# as inline manifests after Cilium (talos.tf): Flux needs a CNI to run. The
# operator installs Flux and keeps it synced with kubernetes/flux/cluster.
# The repository is public, so the GitRepository needs no credentials.
locals {
  # renovate: datasource=github-releases depName=controlplaneio-fluxcd/flux-operator
  flux_operator_version = "v0.64.0"

  flux_instance = {
    apiVersion = "fluxcd.controlplane.io/v1"
    kind       = "FluxInstance"
    metadata   = { name = "flux", namespace = "flux-system" }
    spec = {
      distribution = { version = "2.10.x", registry = "ghcr.io/fluxcd" } # flux2 in mise.toml
      components   = ["source-controller", "kustomize-controller", "helm-controller", "notification-controller"]
      # REQ-031: medium = kustomize/helm-controller concurrency 10, limits 2000m/1Gi and a 5s
      # dependency requeue, so dependsOn chains (layers, per-app Kustomizations) move on quickly.
      cluster = { type = "kubernetes", size = "medium" }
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
      JUPYTER_IMAGE         = local.gpu_enabled ? var.jupyter_gpu_image : var.jupyter_image
    }
  }

  flux_manifests = concat([
    { name = "flux-operator", contents = local.flux_operator_manifest },
    { name = "flux-instance", contents = yamlencode(local.flux_instance) },
    { name = "flux-gpu-settings", contents = yamlencode(local.flux_gpu_settings) },
    ], local.gpu_enabled ? [
    { name = "flux-infra-gpu", contents = yamlencode(local.flux_gpu_layer) },
  ] : [])
}

# REQ-015: the Web UI runs standalone (kubernetes/platform-config/flux-web, read-only
# ServiceAccount); the operator, bound to cluster-admin, must not serve it too.
# WEB_SERVER_PORT=0 turns its embedded UI off (the operator chart does the same).
locals {
  flux_operator_env_anchor = "      - env:\n        - name: RUNTIME_NAMESPACE\n"
  flux_operator_manifest = replace(
    data.http.flux_operator.response_body,
    local.flux_operator_env_anchor,
    "      - env:\n        - name: WEB_SERVER_PORT\n          value: \"0\"\n        - name: RUNTIME_NAMESPACE\n",
  )
}

# Namespace flux-system, the operator CRDs, RBAC and deployment.
data "http" "flux_operator" {
  url = "https://github.com/controlplaneio-fluxcd/flux-operator/releases/download/${local.flux_operator_version}/install.yaml"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Could not download the Flux Operator ${local.flux_operator_version} install manifest."
    }
    postcondition {
      condition     = length(split(local.flux_operator_env_anchor, self.response_body)) == 2
      error_message = "The Flux Operator install manifest changed: the env block that receives WEB_SERVER_PORT=0 was not found exactly once."
    }
  }
}
