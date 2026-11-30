# REQ-001 / T-006 — Spec: specs/requirements.md#REQ-001
# Flux Operator and FluxInstance ride in the machine config after Cilium (Flux needs a CNI).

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
mock_provider "helm" {}
mock_provider "http" {
  mock_data "http" {
    defaults = { status_code = 200, response_body = "kind: Namespace\n" }
  }
}

run "flux_after_cilium" {
  command = plan

  assert {
    condition     = [for m in yamldecode(local.manifests_patch).cluster.inlineManifests : m.name] == ["gateway-api-crds", "cilium", "openbao-namespace", "openbao-bootstrap", "flux-operator", "flux-instance"]
    error_message = "Flux Operator and FluxInstance must come after Cilium"
  }
  assert {
    condition     = data.http.flux_operator.url == "https://github.com/controlplaneio-fluxcd/flux-operator/releases/download/v0.64.0/install.yaml"
    error_message = "Flux Operator v0.64.0 install manifest"
  }
  assert {
    condition     = local.flux_instance.spec.distribution.version == "2.10.x"
    error_message = "Flux distribution follows the flux2 CLI pinned in mise.toml (2.10)"
  }
  assert {
    condition     = local.flux_instance.spec.sync == { kind = "GitRepository", url = "https://github.com/aacecandev/ai-dev-local-infra-starter.git", ref = "refs/heads/main", path = "kubernetes/flux/cluster" }
    error_message = "Flux syncs kubernetes/flux/cluster from the public GitHub repository, main branch, without credentials"
  }
}

run "flux_ref_override" {
  command = plan

  variables {
    flux_ref = "refs/heads/feature/REQ-001-libvirt-vm"
  }

  assert {
    condition     = local.flux_instance.spec.sync.ref == "refs/heads/feature/REQ-001-libvirt-vm"
    error_message = "flux_ref selects the branch Flux syncs"
  }
}

run "rejects_short_ref" {
  command = plan

  variables {
    flux_ref = "main"
  }

  expect_failures = [var.flux_ref]
}
