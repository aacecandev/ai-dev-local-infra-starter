# REQ-026 / T-070 — Grafana admin, generated here and stored only in OpenBao (REQ-010).
# Rotate by incrementing data_json_wo_version and restarting Grafana (it reads the admin
# password at start).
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

ephemeral "random_password" "grafana_admin" {
  length  = 32
  special = false
}

resource "vault_kv_secret_v2" "grafana_admin" {
  mount = "secret"
  name  = "platform/grafana/admin"
  data_json_wo = jsonencode({
    username = "admin"
    password = ephemeral.random_password.grafana_admin.result
  })
  data_json_wo_version = 1
}
