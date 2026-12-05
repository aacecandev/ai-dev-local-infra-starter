# REQ-012 / T-039 — datasets-db credentials (owner `app`, `jupyter`, read-only `reader`, insert-only `serving`), generated here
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

ephemeral "random_password" "jupyter" {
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

# JupyterLab (policy jupyter): reads titanic, owns schema features (REQ-004 / T-043).
resource "vault_kv_secret_v2" "jupyter" {
  mount = "secret"
  name  = "platform/datasets-db/jupyter"
  data_json_wo = jsonencode({
    username = "jupyter"
    password = ephemeral.random_password.jupyter.result
  })
  data_json_wo_version = 1
}

# Read-only role for other applications (no consumer yet; no OpenBao policy reads it).
resource "vault_kv_secret_v2" "reader" {
  mount = "secret"
  name  = "platform/datasets-db/reader"
  data_json_wo = jsonencode({
    username = "reader"
    password = ephemeral.random_password.reader.result
  })
  data_json_wo_version = 1
}

ephemeral "random_password" "serving" {
  length  = 32
  special = false
}

# REQ-027 / T-072 — role serving: the inference API inserts its predictions.
resource "vault_kv_secret_v2" "serving" {
  mount = "secret"
  name  = "platform/datasets-db/serving"
  data_json_wo = jsonencode({
    username = "serving"
    password = ephemeral.random_password.serving.result
  })
  data_json_wo_version = 1
}
