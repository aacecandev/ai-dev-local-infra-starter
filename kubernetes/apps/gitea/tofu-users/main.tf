# REQ-006, REQ-010 / T-030 — Gitea user jupyter.
# REQ-010 exception: gitea_user.password is a regular attribute, so the password lives in this
# (encrypted) state; it is also written to OpenBao
# (write-only) for tofu-token, which logs in as jupyter. The admin credentials are read
# ephemerally and never stored.
terraform {
  required_version = ">= 1.11"
  required_providers {
    vault  = { source = "hashicorp/vault", version = "5.14.0" }
    random = { source = "hashicorp/random", version = "3.9.1" }
    gitea  = { source = "go-gitea/gitea", version = "0.8.1" }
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

ephemeral "vault_kv_secret_v2" "admin" {
  mount = "secret"
  name  = "platform/gitea/admin"
}

provider "gitea" {
  base_url = "http://gitea-http.gitea.svc:3000"
  username = ephemeral.vault_kv_secret_v2.admin.data["username"]
  password = ephemeral.vault_kv_secret_v2.admin.data["password"]
}

resource "random_password" "jupyter" {
  length  = 32
  special = false
}

resource "gitea_user" "jupyter" {
  username             = "jupyter"
  login_name           = "jupyter"
  email                = "jupyter@ai.local.test"
  password             = random_password.jupyter.result
  admin                = false
  must_change_password = false
}

resource "vault_kv_secret_v2" "jupyter_user" {
  mount = "secret"
  name  = "platform/gitea/jupyter-user"
  data_json_wo = jsonencode({
    username = gitea_user.jupyter.username
    password = random_password.jupyter.result
  })
  data_json_wo_version = 1
}

# REQ-030 / T-082 — Gitea user release-bot: Job serving-image-bootstrap dispatches the release
# workflow of mlops/titanic with its token (tofu-token). Write on that repository only (tofu-repos).
resource "random_password" "release_bot" {
  length  = 32
  special = false
}

resource "gitea_user" "release_bot" {
  username             = "release-bot"
  login_name           = "release-bot"
  email                = "release-bot@ai.local.test"
  password             = random_password.release_bot.result
  admin                = false
  must_change_password = false
}

resource "vault_kv_secret_v2" "release_bot_user" {
  mount = "secret"
  name  = "platform/gitea/release-bot-user"
  data_json_wo = jsonencode({
    username = gitea_user.release_bot.username
    password = random_password.release_bot.result
  })
  data_json_wo_version = 1
}
