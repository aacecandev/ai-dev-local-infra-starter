# Create a Gitea repository, with its users, tokens and secrets

Gitea objects (organizations, repositories, users, API tokens) are not created in the UI. They are
OpenTofu code that the tofu-controller applies from Git, so a fork rebuilds them on every new
cluster. This guide adds an organization and repository `myapp`, a bot user with write access, its
API token, and the Kubernetes Secret that carries the token.

## Prerequisites

- A running cluster ([getting-started.md](getting-started.md)) and a fork you can push to.
- `gitea` and its tofu modules healthy: `flux get ks gitea` and
  `kubectl -n flux-system get terraform`.

## How the pieces fit

Each Terraform object in `kubernetes/apps/gitea/terraform.yaml` runs one module in
`flux-system` and is chained with `dependsOn`:

| Terraform object | Module | Creates |
| --- | --- | --- |
| `gitea` | `kubernetes/apps/gitea/tofu` | Admin credentials, database, runner token |
| `gitea-users` | `kubernetes/apps/gitea/tofu-users` | Users (`jupyter`, `release-bot`) and their passwords |
| `gitea-token` | `kubernetes/apps/gitea/tofu-token` | API tokens, created while logged in as the user |
| `gitea-repos` | `kubernetes/apps/gitea/tofu-repos` | Organization `mlops`, repository `titanic`, collaborators |

Every module reads the Gitea admin ephemerally from OpenBao (`platform/gitea/admin`), so no
credential enters Git or the module state, and writes generated credentials back to OpenBao under
`platform/gitea/...` (role `tofu-runner`, which can write `secret/platform/*`) with write-only
attributes (`data_json_wo`).

## 1. Organization and repository

Add to `kubernetes/apps/gitea/tofu-repos/main.tf`, next to `gitea_org.mlops`:

```hcl
resource "gitea_org" "myapp" {
  name        = "myorg"
  full_name   = "My org"
  description = "My applications"
  visibility  = "private"
}

resource "gitea_repository" "myapp" {
  username       = gitea_org.myapp.name
  name           = "myapp"
  description    = "My application"
  private        = true
  default_branch = "main"

  # go-gitea/gitea 0.8.1 defaults that Gitea does not echo back (see the titanic resource).
  ignore_whitespace_conflicts = false
}
```

To start from existing code instead of an empty repository, copy the migration attributes of
`gitea_repository.titanic` (`migration_clone_address`, `migration_service = "git"`,
`mirror = false`). They only act at creation. To reuse the org `mlops`, skip the org resource and
use `gitea_org.mlops.name`.

## 2. A user for the repository

Add to `kubernetes/apps/gitea/tofu-users/main.tf` (copy of `release_bot`):

```hcl
resource "random_password" "myapp_bot" {
  length  = 32
  special = false
}

resource "gitea_user" "myapp_bot" {
  username             = "myapp-bot"
  login_name           = "myapp-bot"
  email                = "myapp-bot@ai.local.test"
  password             = random_password.myapp_bot.result
  admin                = false
  must_change_password = false
}

resource "vault_kv_secret_v2" "myapp_bot_user" {
  mount = "secret"
  name  = "platform/gitea/myapp-bot-user"
  data_json_wo = jsonencode({
    username = gitea_user.myapp_bot.username
    password = random_password.myapp_bot.result
  })
  data_json_wo_version = 1
}
```

Give it access to the repository in `tofu-repos/main.tf` (as `release_bot` does for `titanic`):

```hcl
resource "gitea_repository_collaborator" "myapp_bot" {
  owner      = gitea_org.myapp.name
  repo       = gitea_repository.myapp.name
  username   = "myapp-bot"
  permission = "write"
}
```

`gitea-repos` depends on `gitea-users`, so the user exists first. Dispatching a workflow needs
`write`.

## 3. An API token

`gitea_token` belongs to the logged-in user, so the module logs in as the bot with a second
provider. Add to `kubernetes/apps/gitea/tofu-token/main.tf` (copy of `release_bot`):

```hcl
ephemeral "vault_kv_secret_v2" "myapp_bot" {
  mount = "secret"
  name  = "platform/gitea/myapp-bot-user"
}

provider "gitea" {
  alias    = "myapp_bot"
  base_url = "http://gitea-http.gitea.svc:3000"
  username = ephemeral.vault_kv_secret_v2.myapp_bot.data["username"]
  password = ephemeral.vault_kv_secret_v2.myapp_bot.data["password"]
}

resource "gitea_token" "myapp_bot" {
  provider = gitea.myapp_bot
  name     = "myapp"
  scopes   = ["write:repository"]
}

resource "vault_kv_secret_v2" "myapp_bot_token" {
  mount = "secret"
  name  = "platform/gitea/myapp-bot"
  data_json_wo = jsonencode({
    username = "myapp-bot"
    token    = gitea_token.myapp_bot.token
  })
  data_json_wo_version = 1
}
```

Use the narrowest scopes the consumer needs (`jupyter` has `write:repository` and `read:user`).

## 4. Hand the secret to a workload

A pod never reads OpenBao directly. An External Secrets Operator `ExternalSecret` in the
consumer's namespace copies the path into a Secret, as in
`kubernetes/apps/jupyter/secrets.yaml` (`jupyter-git`):

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: myapp-git
  namespace: myapp
spec:
  refreshInterval: 10m
  secretStoreRef:
    kind: ClusterSecretStore
    name: openbao
  target:
    name: myapp-git
  dataFrom:
    - extract:
        key: platform/gitea/myapp-bot
```

Put it in the application directory (see [create-secret.md](create-secret.md) for the general
pattern). Credentials a Gitea workflow needs go to Actions secrets instead:
[create-gitea-workflow.md](create-gitea-workflow.md).

## 5. Commit and push

```bash
git switch -c feat/gitea-myapp
git add kubernetes/apps/gitea
git commit -m "feat(gitea): organization, repository and bot user for myapp"
git push -u origin feat/gitea-myapp
```

Merge into `main` of your fork. Flux reads `main`; the Terraform objects run (`interval: 1h`,
retry every minute) without further steps.

## Check it

```bash
flux reconcile source git flux-system
kubectl -n flux-system get terraform gitea-users gitea-token gitea-repos
kubectl -n gitea get secret gitea-admin -o jsonpath='{.data.password}' | base64 -d   # admin password
```

- All three objects `READY True`. A plan error is in `kubectl -n flux-system describe terraform
  <name>`; a user not found is `gitea-users` still running (the others retry).
- `https://gitea.ai.local.test/myorg/myapp` exists, and the user is a collaborator.
- `mise run bao:secrets -- platform/gitea/myapp-bot` prints the token.

Rotation does not happen by itself: `data_json_wo` only changes when you increment
`data_json_wo_version` (the header of `kubernetes/apps/harbor/tofu-ci/main.tf` describes it for
the Harbor robot).
