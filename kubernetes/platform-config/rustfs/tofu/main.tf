# REQ-010 / T-031 — RustFS admin and jupyter credentials, generated here and stored only in
# OpenBao (ephemeral passwords, write-only attributes). The RustFS Operator needs access keys of
# at least 8 characters. Rotate by incrementing data_json_wo_version.
terraform {
  required_version = ">= 1.11"
  required_providers {
    vault  = { source = "hashicorp/vault", version = "5.14.0" }
    random = { source = "hashicorp/random", version = "3.9.1" }
  }
}

provider "vault" {
  address          = "http://openbao.openbao.svc:8200"
  skip_child_token = true
  auth_login {
    path = "auth/kubernetes/login"
    parameters = {
      role = "tofu-runner"
      jwt  = file("/var/run/secrets/kubernetes.io/serviceaccount/token")
    }
  }
}

ephemeral "random_password" "admin" {
  length  = 40
  special = false
}

ephemeral "random_password" "jupyter" {
  length  = 40
  special = false
}

# Tenant admin (spec.credsSecret).
resource "vault_kv_secret_v2" "admin" {
  mount = "secret"
  name  = "platform/rustfs/admin"
  data_json_wo = jsonencode({
    accesskey = "rustfs-admin"
    secretkey = ephemeral.random_password.admin.result
  })
  data_json_wo_version = 1
}

# User jupyter, policy datasets-rw (Tenant spec.users).
resource "vault_kv_secret_v2" "jupyter" {
  mount = "secret"
  name  = "platform/rustfs/jupyter"
  data_json_wo = jsonencode({
    accesskey = "jupyter-datasets"
    secretkey = ephemeral.random_password.jupyter.result
  })
  data_json_wo_version = 1
}

# User prefect, policy datasets-rw (Tenant spec.users; REQ-011).
ephemeral "random_password" "prefect" {
  length  = 40
  special = false
}

resource "vault_kv_secret_v2" "prefect" {
  mount = "secret"
  name  = "platform/rustfs/prefect"
  data_json_wo = jsonencode({
    accesskey = "prefect-datasets"
    secretkey = ephemeral.random_password.prefect.result
  })
  data_json_wo_version = 1
}
