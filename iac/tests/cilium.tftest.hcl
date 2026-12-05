# REQ-002 / T-009 — Spec: specs/requirements.md#REQ-002
# Cilium and the Gateway API CRDs ride in the machine config as Talos inline manifests.

mock_provider "libvirt" {}
mock_provider "sops" {
  mock_data "sops_file" {
    defaults = { data = { data = "bW9jaw==" } }
  }
}

# CI has no .secrets/: read the CA certificate from a fixture.
variables {
  secrets_dir = "tests/fixtures/.secrets"
}
mock_provider "talos" {}
mock_provider "local" {}
mock_provider "helm" {
  mock_data "helm_template" {
    defaults = {
      manifest = "kind: DaemonSet\nmetadata:\n  name: cilium\n"
    }
  }
}
mock_provider "http" {
  mock_data "http" {
    defaults = {
      status_code   = 200
      response_body = "kind: CustomResourceDefinition\nmetadata:\n  name: gateways.gateway.networking.k8s.io\n      - env:\n        - name: RUNTIME_NAMESPACE\n"
    }
  }
}

run "cilium_inline_manifests" {
  command = plan

  assert {
    condition     = slice([for m in yamldecode(local.manifests_patch).cluster.inlineManifests : m.name], 0, 2) == ["gateway-api-crds", "cilium"]
    error_message = "Gateway API CRDs must be applied before Cilium (the operator only checks for them at startup)"
  }
  assert {
    condition     = contains(data.talos_machine_configuration.this.config_patches, local.manifests_patch)
    error_message = "inline manifests patch must be part of the machine configuration"
  }
  assert {
    condition     = data.http.gateway_api_crds.url == "https://github.com/kubernetes-sigs/gateway-api/releases/download/${local.gateway_api_version}/standard-install.yaml"
    error_message = "Gateway API standard CRDs from the pinned release"
  }
  assert {
    condition     = data.helm_template.cilium.chart == "cilium" && data.helm_template.cilium.version == "1.20.5" && data.helm_template.cilium.namespace == "kube-system" && data.helm_template.cilium.kube_version == "1.37.3"
    error_message = "Cilium 1.20.5 rendered for Kubernetes 1.37.3 in kube-system"
  }
  assert {
    condition     = yamldecode(data.helm_template.cilium.values[0]).kubeProxyReplacement == true && yamldecode(data.helm_template.cilium.values[0]).k8sServiceHost == "localhost" && yamldecode(data.helm_template.cilium.values[0]).k8sServicePort == 7445
    error_message = "kube-proxy replacement through KubePrism (localhost:7445)"
  }
  assert {
    condition     = yamldecode(data.helm_template.cilium.values[0]).l2announcements.enabled == true && yamldecode(data.helm_template.cilium.values[0]).gatewayAPI.enabled == true
    error_message = "L2 announcements and Gateway API enabled (REQ-002)"
  }
  assert {
    condition     = yamldecode(data.helm_template.cilium.values[0]).ipv4NativeRoutingCIDR == "10.244.0.0/16"
    error_message = "native routing CIDR must match the Talos pod subnet"
  }
}

run "rejects_failed_crd_download" {
  command = plan

  override_data {
    target = data.http.gateway_api_crds
    values = {
      status_code   = 404
      response_body = "Not Found"
    }
  }

  expect_failures = [data.http.gateway_api_crds]
}
