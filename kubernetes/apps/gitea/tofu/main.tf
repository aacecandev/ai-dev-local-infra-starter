# REQ-010 / T-029 — Gitea admin and database credentials, generated here and stored only in
# OpenBao. Ephemeral passwords + write-only attributes: nothing readable in the plan or state.
# Rotate one by incrementing its data_json_wo_version (and updating the app that holds it).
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
  length  = 32
  special = false
}

ephemeral "random_password" "db" {
  length  = 32
  special = false
}

resource "vault_kv_secret_v2" "admin" {
  mount = "secret"
  name  = "platform/gitea/admin"
  data_json_wo = jsonencode({
    username = "gitea_admin"
    password = ephemeral.random_password.admin.result
  })
  data_json_wo_version = 1
}

# Owner of the CNPG database "app" (Gitea [database] USER and NAME).
resource "vault_kv_secret_v2" "db" {
  mount = "secret"
  name  = "platform/gitea/db"
  data_json_wo = jsonencode({
    username = "app"
    password = ephemeral.random_password.db.result
  })
  data_json_wo_version = 1
}

# REQ-023 / T-062 — global runner registration token. Gitea reads it at start
# (GITEA_RUNNER_REGISTRATION_TOKEN, at least 32 characters) and the runner registers with it.
# Rotate: increment data_json_wo_version and restart Gitea; registered runners keep working.
ephemeral "random_password" "runner_token" {
  length  = 48
  special = false
}

resource "vault_kv_secret_v2" "runner_token" {
  mount = "secret"
  name  = "platform/gitea/runner-token"
  data_json_wo = jsonencode({
    token = ephemeral.random_password.runner_token.result
  })
  data_json_wo_version = 1
}
