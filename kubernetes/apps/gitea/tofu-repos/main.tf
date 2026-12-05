# REQ-017 / T-051 — organization mlops and its repository titanic, with jupyter as a writer.
# REQ-022 / T-063 — titanic is a copy of this repository from GitHub.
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

# REQ-022 / T-063: a one-time copy of this repository (public on GitHub, so no token), not a
# mirror: Gitea owns it afterwards and its workflows (.gitea/workflows) run here. The migration
# attributes only act at creation; changing them replaces the repository.
resource "gitea_repository" "titanic" {
  username                = gitea_org.mlops.name
  name                    = "titanic"
  description             = "Titanic survival: data cleaning, EDA, training (MLOps reference project)"
  private                 = true
  default_branch          = "main"
  migration_clone_address = "https://github.com/aacecandev/ai-dev-local-infra-starter.git"
  migration_service       = "git"
  mirror                  = false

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

# REQ-030 / T-082: dispatching a workflow needs write access to the repository.
resource "gitea_repository_collaborator" "release_bot" {
  owner      = gitea_org.mlops.name
  repo       = gitea_repository.titanic.name
  username   = "release-bot"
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
