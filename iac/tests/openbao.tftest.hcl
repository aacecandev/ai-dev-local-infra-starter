# REQ-009 / T-013 — Spec: specs/requirements.md#REQ-009
# The OpenBao namespace and bootstrap Secret (static unseal key, CA bundle, admin password)
# reach the cluster as Talos inline manifests, decrypted from .secrets/ by OpenTofu.

mock_provider "libvirt" {}
mock_provider "talos" {}
mock_provider "local" {}
mock_provider "helm" {}
mock_provider "http" {
  mock_data "http" {
    defaults = { status_code = 200, response_body = "      - env:\n        - name: RUNTIME_NAMESPACE\n" }
  }
}
mock_provider "sops" {
  mock_data "sops_file" {
    defaults = { data = { data = "bW9jaw==" } }
  }
}

# CI has no .secrets/: read the CA certificate from a fixture.
variables {
  secrets_dir = "tests/fixtures/.secrets"
}

override_data {
  target = data.sops_file.openbao_unseal
  values = { data = { data = "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY=" } }
}
override_data {
  target = data.sops_file.ca_key
  values = { data = { data = "fake-ca-key-for-tests\n" } }
}
override_data {
  target = data.sops_file.tofu_state_passphrase
  values = { data = { data = "tofu-state-passphrase-for-tests\n" } }
}
override_data {
  target = data.sops_file.openbao_admin_password
  values = { data = { data = "admin-password-for-tests\n" } }
}

run "openbao_bootstrap_secret" {
  command = plan

  assert {
    condition     = slice([for m in yamldecode(local.manifests_patch).cluster.inlineManifests : m.name], 2, 4) == ["openbao-namespace", "openbao-bootstrap"]
    error_message = "OpenBao namespace and bootstrap Secret come right after Cilium"
  }
  assert {
    condition     = local.openbao_namespace.metadata.name == "openbao" && local.openbao_namespace.metadata.labels["pod-security.kubernetes.io/enforce"] == "restricted"
    error_message = "namespace openbao enforces the restricted Pod Security level"
  }
  assert {
    condition     = local.openbao_bootstrap.metadata.namespace == "openbao" && local.openbao_bootstrap.type == "Opaque"
    error_message = "bootstrap Secret lives in openbao"
  }
  assert {
    # Already base64: passed through so the mounted file holds the 32 raw bytes.
    condition     = local.openbao_bootstrap.data["unseal.key"] == "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="
    error_message = "unseal key goes unchanged into data"
  }
  assert {
    condition     = local.openbao_bootstrap.stringData["ca-bundle.pem"] == "CERT\nfake-ca-key-for-tests\n"
    error_message = "CA bundle is the certificate followed by its private key"
  }
  assert {
    condition     = local.openbao_bootstrap.stringData["admin-password"] == "admin-password-for-tests"
    error_message = "admin password from openbao-admin-password.sops, without a trailing newline"
  }
  assert {
    # REQ-010: OpenBao self-init stores it; tofu-controller runners encrypt their state with it.
    condition     = local.openbao_bootstrap.stringData["tofu-state-passphrase"] == "tofu-state-passphrase-for-tests"
    error_message = "OpenTofu state passphrase from tofu-state-passphrase.sops, without a trailing newline"
  }
}
