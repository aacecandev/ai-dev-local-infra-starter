# REQ-022 / T-061 — Harbor credentials (database owner, admin, internal secrets, registry user),
# generated here and stored only in OpenBao (REQ-010). Rotate by incrementing
# data_json_wo_version, then restart Harbor. The admin password is seeded only into an empty
# database: change it in the UI with the old one first. The S3 keys live in the rustfs module
# (platform/rustfs/harbor).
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

# Owner `app` of the database registry.
resource "vault_kv_secret_v2" "db" {
  mount = "secret"
  name  = "platform/harbor/db"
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

# Harbor admin (UI, API, projects and robot accounts).
resource "vault_kv_secret_v2" "admin" {
  mount = "secret"
  name  = "platform/harbor/admin"
  data_json_wo = jsonencode({
    username = "admin"
    password = ephemeral.random_password.admin.result
  })
  data_json_wo_version = 1
}

# Lengths are Harbor's: the encryption key and the service secrets are 16 characters, the CSRF
# key 32.
ephemeral "random_password" "secret_key" {
  length  = 16
  special = false
}

ephemeral "random_password" "core" {
  length  = 16
  special = false
}

ephemeral "random_password" "jobservice" {
  length  = 16
  special = false
}

ephemeral "random_password" "registry_http" {
  length  = 16
  special = false
}

ephemeral "random_password" "csrf" {
  length  = 32
  special = false
}

# Keys as the chart expects them in its existing secrets (harbor-internal).
resource "vault_kv_secret_v2" "internal" {
  mount = "secret"
  name  = "platform/harbor/internal"
  data_json_wo = jsonencode({
    secretKey            = ephemeral.random_password.secret_key.result
    secret               = ephemeral.random_password.core.result
    CSRF_KEY             = ephemeral.random_password.csrf.result
    JOBSERVICE_SECRET    = ephemeral.random_password.jobservice.result
    REGISTRY_HTTP_SECRET = ephemeral.random_password.registry_http.result
  })
  data_json_wo_version = 1
}

ephemeral "random_password" "registry" {
  length  = 32
  special = false
}

# User core and jobservice log in to the registry with; the registry checks the bcrypt line.
# Hashed once here: a hash made at every ExternalSecret refresh would change the Secret each time.
resource "vault_kv_secret_v2" "registry" {
  mount = "secret"
  name  = "platform/harbor/registry"
  data_json_wo = jsonencode({
    REGISTRY_PASSWD   = ephemeral.random_password.registry.result
    REGISTRY_HTPASSWD = "harbor_registry_user:${bcrypt(ephemeral.random_password.registry.result)}"
  })
  data_json_wo_version = 1
}
