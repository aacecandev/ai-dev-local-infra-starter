# REQ-010 / T-028 — spike: one write-only credential in OpenBao from tofu-controller.
# The value must not appear in the plan or the (encrypted) state.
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

ephemeral "random_password" "check" {
  length  = 32
  special = false
}

resource "vault_kv_secret_v2" "check" {
  mount                = "secret"
  name                 = "platform/spike/check"
  data_json_wo         = jsonencode({ value = ephemeral.random_password.check.result })
  data_json_wo_version = 1
}
