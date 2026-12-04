# REQ-006, REQ-010 / T-030 — API token of the Gitea user jupyter (git push from JupyterLab).
# gitea_token creates a token for the authenticated user, so this provider logs in as
# jupyter. Gitea generates the token: it stays in this (encrypted) state and is written to
# OpenBao write-only, where JupyterLab reads it (ExternalSecret jupyter-git).
terraform {
  required_version = ">= 1.11"
  required_providers {
    vault = { source = "hashicorp/vault", version = "5.14.0" }
    gitea = { source = "go-gitea/gitea", version = "0.8.1" }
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

ephemeral "vault_kv_secret_v2" "jupyter" {
  mount = "secret"
  name  = "platform/gitea/jupyter-user"
}

provider "gitea" {
  base_url = "http://gitea-http.gitea.svc:3000"
  username = ephemeral.vault_kv_secret_v2.jupyter.data["username"]
  password = ephemeral.vault_kv_secret_v2.jupyter.data["password"]
}

resource "gitea_token" "jupyter" {
  name   = "jupyter"
  scopes = ["write:repository", "read:user"]
}

resource "vault_kv_secret_v2" "jupyter_token" {
  mount = "secret"
  name  = "platform/gitea/jupyter"
  data_json_wo = jsonencode({
    username = "jupyter"
    token    = gitea_token.jupyter.token
  })
  data_json_wo_version = 1
}
