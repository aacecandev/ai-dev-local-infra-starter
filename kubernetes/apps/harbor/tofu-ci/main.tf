# REQ-024 / T-064 — what the release pipeline pushes with: Harbor project mlops and a robot
# account that can only push and pull in it. The robot secret goes to OpenBao and to the Gitea
# organization mlops (secret HARBOR_PASSWORD, variable HARBOR_USERNAME), where workflows read it.
# REQ-010 exception: gitea_org_actions_secret has no write-only attribute, so the secret is a regular
# random_password: it stays in this (encrypted) state, like the jupyter Gitea token (REQ-010).
# Rotate by tainting random_password.robot (tofu-controller replan) and incrementing
# secret_wo_version and data_json_wo_version.
terraform {
  required_version = ">= 1.11"
  required_providers {
    vault  = { source = "hashicorp/vault", version = "5.14.0" }
    random = { source = "hashicorp/random", version = "3.9.1" }
    harbor = { source = "goharbor/harbor", version = "3.12.5" }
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

ephemeral "vault_kv_secret_v2" "harbor_admin" {
  mount = "secret"
  name  = "platform/harbor/admin"
}

ephemeral "vault_kv_secret_v2" "gitea_admin" {
  mount = "secret"
  name  = "platform/gitea/admin"
}

provider "harbor" {
  url      = "http://harbor.harbor.svc"
  username = ephemeral.vault_kv_secret_v2.harbor_admin.data["username"]
  password = ephemeral.vault_kv_secret_v2.harbor_admin.data["password"]
}

provider "gitea" {
  base_url = "http://gitea-http.gitea.svc:3000"
  username = ephemeral.vault_kv_secret_v2.gitea_admin.data["username"]
  password = ephemeral.vault_kv_secret_v2.gitea_admin.data["password"]
}

resource "harbor_project" "mlops" {
  name   = "mlops"
  public = false
}

# Harbor robot secrets need an upper-case letter, a lower-case letter and a digit.
resource "random_password" "robot" {
  length      = 40
  special     = false
  min_upper   = 1
  min_lower   = 1
  min_numeric = 1
}

resource "harbor_robot_account" "ci" {
  name              = "gitea-ci"
  description       = "Gitea Actions release pipeline (REQ-024)"
  level             = "project"
  secret_wo         = random_password.robot.result
  secret_wo_version = 1
  permissions {
    kind      = "project"
    namespace = harbor_project.mlops.name
    access {
      action   = "push"
      resource = "repository"
    }
    access {
      action   = "pull"
      resource = "repository"
    }
  }
}

resource "vault_kv_secret_v2" "ci_robot" {
  mount = "secret"
  name  = "platform/harbor/ci-robot"
  data_json_wo = jsonencode({
    username = harbor_robot_account.ci.full_name
    password = random_password.robot.result
  })
  data_json_wo_version = 1
}

resource "gitea_org_actions_variable" "harbor_username" {
  org           = "mlops"
  variable_name = "HARBOR_USERNAME"
  value         = harbor_robot_account.ci.full_name
}

resource "gitea_org_actions_secret" "harbor_password" {
  org          = "mlops"
  secret_name  = "HARBOR_PASSWORD"
  secret_value = random_password.robot.result
}

# REQ-025 / T-068 — robot the cluster pulls with (the inference API's pods and Flux's tag
# lookup): pull only, in project mlops. Its secret is ephemeral: write-only into Harbor and
# OpenBao, never in this state.
ephemeral "random_password" "pull" {
  length      = 40
  special     = false
  min_upper   = 1
  min_lower   = 1
  min_numeric = 1
}

resource "harbor_robot_account" "pull" {
  name              = "cluster-pull"
  description       = "Cluster image pulls (REQ-025)"
  level             = "project"
  secret_wo         = ephemeral.random_password.pull.result
  secret_wo_version = 1
  permissions {
    kind      = "project"
    namespace = harbor_project.mlops.name
    # Pull also covers the registry's tag list (/v2/<repo>/tags/list) that Flux reads.
    access {
      action   = "pull"
      resource = "repository"
    }
  }
}

resource "vault_kv_secret_v2" "pull_robot" {
  mount = "secret"
  name  = "platform/harbor/pull-robot"
  data_json_wo = jsonencode({
    username = harbor_robot_account.pull.full_name
    password = ephemeral.random_password.pull.result
  })
  data_json_wo_version = 1
}
