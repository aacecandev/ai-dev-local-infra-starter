# REQ-009 / T-013 — OpenBao namespace and bootstrap Secret, shipped as Talos
# inline manifests so OpenBao can auto-unseal (static seal) and self-initialize
# on its first start. OpenTofu decrypts the inputs from .secrets/ with SOPS
# (SOPS_AGE_KEY_FILE from mise.toml); the age key never leaves the host.
# The decrypted values end up in the Talos machine config and the local
# OpenTofu state, both outside Git.

data "sops_file" "openbao_unseal" {
  source_file = "${local.secrets_dir}/openbao-unseal.key.sops"
  input_type  = "json"
}

data "sops_file" "openbao_admin_password" {
  source_file = "${local.secrets_dir}/openbao-admin-password.sops"
  input_type  = "json"
}

# REQ-010: passphrase of the tofu-controller OpenTofu state encryption (pbkdf2).
data "sops_file" "tofu_state_passphrase" {
  source_file = "${local.secrets_dir}/tofu-state-passphrase.sops"
  input_type  = "json"
}

data "sops_file" "ca_key" {
  source_file = "${local.secrets_dir}/ca.key.sops"
  input_type  = "json"
}

locals {
  openbao_namespace = {
    apiVersion = "v1"
    kind       = "Namespace"
    metadata = {
      name   = "openbao"
      labels = { "pod-security.kubernetes.io/enforce" = "restricted" }
    }
  }

  openbao_bootstrap = {
    apiVersion = "v1"
    kind       = "Secret"
    type       = "Opaque"
    metadata   = { name = "openbao-bootstrap", namespace = "openbao" }
    # Stored as base64 by secrets:init, so it passes through unchanged and the
    # mounted file holds the 32 raw bytes the static seal expects.
    data = { "unseal.key" = data.sops_file.openbao_unseal.data["data"] }
    stringData = {
      # Imported into the PKI engine by the self-initialization.
      "ca-bundle.pem" = "${file("${local.secrets_dir}/ca.crt")}${data.sops_file.ca_key.data["data"]}"
      # Trimmed: OpenBao creates the admin user with the exact env value.
      "admin-password"        = trimspace(data.sops_file.openbao_admin_password.data["data"])
      "tofu-state-passphrase" = trimspace(data.sops_file.tofu_state_passphrase.data["data"])
    }
  }

  openbao_manifests = [
    { name = "openbao-namespace", contents = yamlencode(local.openbao_namespace) },
    { name = "openbao-bootstrap", contents = yamlencode(local.openbao_bootstrap) },
  ]
}
