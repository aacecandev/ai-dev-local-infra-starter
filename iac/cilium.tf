# REQ-002 / T-009 — Cilium (CNI, kube-proxy replacement, L2, Gateway API) and the
# Gateway API CRDs, rendered offline and shipped as Talos inline manifests
# (talos.tf). No Helm release: change the version or values here and apply.
# The LB IPAM pool and L2 announcement policy need Cilium's CRDs, so Flux adds them later.
locals {
  # renovate: datasource=helm depName=cilium registryUrl=https://helm.cilium.io
  cilium_version = "1.20.5"
  # renovate: datasource=github-releases depName=kubernetes-sigs/gateway-api
  gateway_api_version = "v1.7.0" # the Gateway API release Cilium 1.20 targets
}

# Talos ships no Gateway API CRDs; they must exist before the Cilium operator
# starts, because it only checks for them at boot.
data "http" "gateway_api_crds" {
  url = "https://github.com/kubernetes-sigs/gateway-api/releases/download/${local.gateway_api_version}/standard-install.yaml"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Could not download the Gateway API ${local.gateway_api_version} CRDs."
    }
  }
}

data "helm_template" "cilium" {
  name         = "cilium"
  namespace    = "kube-system"
  repository   = "https://helm.cilium.io"
  chart        = "cilium"
  version      = local.cilium_version
  kube_version = var.kubernetes_version
  include_crds = true
  skip_tests   = true

  values = [file("${path.module}/cilium-values.yaml")]
}
