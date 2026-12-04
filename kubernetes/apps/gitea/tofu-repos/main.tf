# REQ-017 / T-051 — organization mlops and its repository titanic, with jupyter as a writer.
# Runs as the Gitea admin, read ephemerally from OpenBao (never stored); nothing secret is in
# this state.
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

ephemeral "vault_kv_secret_v2" "admin" {
  mount = "secret"
  name  = "platform/gitea/admin"
}

provider "gitea" {
  base_url = "http://gitea-http.gitea.svc:3000"
  username = ephemeral.vault_kv_secret_v2.admin.data["username"]
  password = ephemeral.vault_kv_secret_v2.admin.data["password"]
}

resource "gitea_org" "mlops" {
  name        = "mlops"
  full_name   = "MLOps"
  description = "MLOps projects of the local platform"
  visibility  = "private"
}

resource "gitea_repository" "titanic" {
  username       = gitea_org.mlops.name
  name           = "titanic"
  description    = "Titanic survival: data cleaning, EDA, training (MLOps reference project)"
  private        = true
  auto_init      = true
  readme         = "Default"
  gitignores     = "Python"
  default_branch = "main"

  # go-gitea/gitea 0.8.1 defaults that Gitea does not echo back; without these every
  # reconciliation would plan an update.
  ignore_whitespace_conflicts = false
  lifecycle {
    ignore_changes = [migration_mirror_interval] # mirrors only
  }
}

resource "gitea_repository_collaborator" "jupyter" {
  owner      = gitea_org.mlops.name
  repo       = gitea_repository.titanic.name
  username   = "jupyter"
  permission = "write"
}

# A protected branch rejects force pushes and deletion; enable_push keeps normal pushes for
# everyone with write access (JupyterLab pushes to main directly).
resource "gitea_repository_branch_protection" "main" {
  username    = gitea_org.mlops.name
  name        = gitea_repository.titanic.name
  rule_name   = "main"
  enable_push = true
}
