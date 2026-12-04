# REQ-012 / T-039 — datasets-db credentials (owner `app`, read-only `reader`), generated here
# and stored only in OpenBao (REQ-010). Rotate by incrementing data_json_wo_version.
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

ephemeral "random_password" "owner" {
  length  = 32
  special = false
}

ephemeral "random_password" "reader" {
  length  = 32
  special = false
}

# Owner of the database `datasets`: the Prefect flows (policy prefect).
resource "vault_kv_secret_v2" "owner" {
  mount = "secret"
  name  = "platform/datasets-db/owner"
  data_json_wo = jsonencode({
    username = "app"
    password = ephemeral.random_password.owner.result
  })
  data_json_wo_version = 1
}

# Read-only role: JupyterLab (policy jupyter) and later consumers.
resource "vault_kv_secret_v2" "reader" {
  mount = "secret"
  name  = "platform/datasets-db/reader"
  data_json_wo = jsonencode({
    username = "reader"
    password = ephemeral.random_password.reader.result
  })
  data_json_wo_version = 1
}
