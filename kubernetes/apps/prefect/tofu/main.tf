# REQ-011 / T-036 — Prefect database and UI/API (basic auth) credentials, generated here and stored only in OpenBao
# (REQ-010). Rotate by incrementing data_json_wo_version.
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

ephemeral "random_password" "db" {
  length  = 32
  special = false
}

# Owner of the CNPG database "app".
resource "vault_kv_secret_v2" "db" {
  mount = "secret"
  name  = "platform/prefect/db"
  data_json_wo = jsonencode({
    username = "app"
    password = ephemeral.random_password.db.result
  })
  data_json_wo_version = 1
}

ephemeral "random_password" "admin" {
  length  = 32
  special = false
}

# Basic auth of the Prefect API and UI (PREFECT_SERVER_API_AUTH_STRING).
resource "vault_kv_secret_v2" "admin" {
  mount = "secret"
  name  = "platform/prefect/admin"
  data_json_wo = jsonencode({
    username = "admin"
    password = ephemeral.random_password.admin.result
  })
  data_json_wo_version = 1
}
