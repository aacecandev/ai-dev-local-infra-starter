# REQ-014 / T-045 — MLflow credentials (database owner, admin, users jupyter, prefect and serving, Flask secret key),
# generated here and stored only in OpenBao (REQ-010). Rotate by incrementing
# data_json_wo_version, then (docs/guides/mlflow.md, "Rotate credentials"):
# - jupyter: delete the mlflow-users Job; Flux recreates it and it sets the new password;
# - admin: MLflow seeds the admin only into an empty auth database, so change the admin password
#   through the API with the old one before restarting MLflow;
# - db, flask: restart MLflow.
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

ephemeral "random_password" "db" {
  length  = 32
  special = false
}

# Owner `app` of the databases mlflow and mlflow_auth.
resource "vault_kv_secret_v2" "db" {
  mount = "secret"
  name  = "platform/mlflow/db"
  data_json_wo = jsonencode({
    username = "app"
    password = ephemeral.random_password.db.result
  })
  data_json_wo_version = 1
}

ephemeral "random_password" "admin" {
  length  = 32
  special = false
}

# MLflow admin: UI and user management (basic auth).
resource "vault_kv_secret_v2" "admin" {
  mount = "secret"
  name  = "platform/mlflow/admin"
  data_json_wo = jsonencode({
    username = "admin"
    password = ephemeral.random_password.admin.result
  })
  data_json_wo_version = 1
}

ephemeral "random_password" "jupyter" {
  length  = 32
  special = false
}

# MLflow user jupyter (JupyterLab, policy jupyter), created by the mlflow-users Job.
resource "vault_kv_secret_v2" "jupyter" {
  mount = "secret"
  name  = "platform/mlflow/jupyter"
  data_json_wo = jsonencode({
    username = "jupyter"
    password = ephemeral.random_password.jupyter.result
  })
  data_json_wo_version = 1
}

ephemeral "random_password" "prefect" {
  length  = 32
  special = false
}

# MLflow user prefect (training flow, policy prefect, REQ-021), created by the mlflow-users Job.
resource "vault_kv_secret_v2" "prefect" {
  mount = "secret"
  name  = "platform/mlflow/prefect"
  data_json_wo = jsonencode({
    username = "prefect"
    password = ephemeral.random_password.prefect.result
  })
  data_json_wo_version = 1
}

ephemeral "random_password" "serving" {
  length  = 32
  special = false
}

# MLflow user serving (inference API, REQ-025): no grant, it reads through the default READ.
resource "vault_kv_secret_v2" "serving" {
  mount = "secret"
  name  = "platform/mlflow/serving"
  data_json_wo = jsonencode({
    username = "serving"
    password = ephemeral.random_password.serving.result
  })
  data_json_wo_version = 1
}

ephemeral "random_password" "flask" {
  length  = 64
  special = false
}

# Flask secret key of the MLflow server (CSRF), passed to the chart with valuesFrom.
resource "vault_kv_secret_v2" "flask" {
  mount = "secret"
  name  = "platform/mlflow/flask"
  data_json_wo = jsonencode({
    secretKey = ephemeral.random_password.flask.result
  })
  data_json_wo_version = 1
}
