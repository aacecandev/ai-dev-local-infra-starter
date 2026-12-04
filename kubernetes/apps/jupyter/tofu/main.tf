# REQ-010 / T-032 — JupyterLab UI token, generated here and stored only in OpenBao
# (ephemeral password, write-only attribute). Rotate by incrementing data_json_wo_version.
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

ephemeral "random_password" "token" {
  length  = 48
  special = false
}

resource "vault_kv_secret_v2" "token" {
  mount                = "secret"
  name                 = "platform/jupyter/token"
  data_json_wo         = jsonencode({ token = ephemeral.random_password.token.result })
  data_json_wo_version = 1
}
