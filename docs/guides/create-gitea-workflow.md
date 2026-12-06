# Create a Gitea Actions workflow

A workflow in `.gitea/workflows/` runs on the in-cluster runner: every job is a pod in namespace
`gitea-actions`, there is no Docker. How the runner works, its labels and troubleshooting are in
[gitea-actions.md](gitea-actions.md); this guide only shows how to write a workflow for it.

## Prerequisites

- A Gitea repository, for example `myorg/myapp` ([create-gitea-repository.md](create-gitea-repository.md)).
- The runner is up: `kubectl -n gitea-actions get pods` shows `gitea-runner-0` Ready.
- The host trusts the local CA (`mise run ca:trust`) and can push to
  `https://gitea.ai.local.test`.

## What the runner gives you

- Labels (`runs-on`): `ubuntu-latest` (general jobs, Node included) and `kaniko` (image builds).
  Both come from `runner.labels` in `kubernetes/apps/gitea-actions/config.yaml`.
- `container:` in a job replaces the label's image. Docker actions (`runs.using: docker`) and
  `docker://` steps do not work: use JavaScript or composite actions.
- The local CA is mounted at `/etc/local-ca/ca.crt` and already configured for Git, Node and
  Go tools, so `https://gitea.ai.local.test` and `https://harbor.ai.local.test` verify without
  extra flags. For curl add `--cacert /etc/local-ca/ca.crt`.
- A job pod has no Kubernetes ServiceAccount token (`automountServiceAccountToken: false`) and
  a 4 GiB memory limit: a workflow cannot call the cluster API.

## 1. Write the workflow

Create `.gitea/workflows/ci.yaml` in the repository `myapp`. Gitea reads `.gitea/workflows`;
GitHub reads `.github/workflows`, so the same repository can hold both.

```yaml
name: ci

on:
  push:
    branches: [main]
  workflow_dispatch:

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      # Plain git, as in .gitea/workflows/release.yaml: the token is the job's own.
      - name: Clone
        env:
          TOKEN: ${{ github.token }}
          SERVER: ${{ github.server_url }}
          REPO: ${{ github.repository }}
          SHA: ${{ github.sha }}
        run: |
          git clone --quiet "${SERVER%%://*}://x-access-token:${TOKEN}@${SERVER#*://}/${REPO}.git" src
          git -C src checkout --quiet "$SHA"
      - name: Test
        working-directory: src
        run: ./scripts/run.sh test
```

`uses: owner/action` resolves on github.com; give the full URL and pin by commit SHA, as the
release workflow does (`uses: https://github.com/osscontainertools/kaniko-action@<sha> # v1.1.0`).
`actions/checkout` is not required: the clone above works anywhere.

## 2. Secrets and variables

Read them as `secrets.NAME` and `vars.NAME`, and pass them through `env:` to the step that needs
them (the release workflow does so for Harbor credentials). Where they come from:

| Scope | Where to define it | Example |
| --- | --- | --- |
| Organization (all repositories of the org) | OpenTofu: `gitea_org_actions_secret` and `gitea_org_actions_variable` in a tofu module | `kubernetes/apps/harbor/tofu-ci/main.tf`: `HARBOR_USERNAME` (variable), `HARBOR_PASSWORD` (secret) |
| One repository or one run | Gitea UI: repository, Settings, Actions | For values that are not worth a module |
| The job itself | Nothing to define | `github.token`, valid for that run only |

An organization secret from OpenTofu, modeled on `harbor_password`:

```hcl
resource "gitea_org_actions_secret" "myapp_token" {
  org          = "myorg"
  secret_name  = "MYAPP_TOKEN"
  secret_value = random_password.myapp.result
}
```

The module needs the Gitea admin provider and a `dependsOn` for the Terraform object that creates
the organization (`gitea-repos`), as `harbor-ci` does. Rules of thumb: secrets only in `env:` of
the step that uses them, never echoed; a value that contains `$` (the Harbor robot name does)
travels in an environment variable, never inline in `run:`.

## 3. Commit and push

Workflows live in the application repository, not in the fork's Flux tree:

```bash
git add .gitea/workflows/ci.yaml
git commit -m "ci: run the tests on Gitea"
git push https://gitea.ai.local.test/myorg/myapp.git main
```

Git asks for a user: use a collaborator and its token
(`mise run bao:secrets -- platform/gitea/myapp-bot`) or the admin
(`mise run bao:secrets -- platform/gitea/admin`). `main` of `mlops/titanic` rejects force pushes
and a push with no new commit starts no run (see "Test the release pipeline" in
[gitea-actions.md](gitea-actions.md)).

## Check it

1. Open `https://gitea.ai.local.test/myorg/myapp/actions`: run `ci`, job `test`.
2. Watch the job pod: `kubectl -n gitea-actions get pods -w`.
3. A job stuck in "Waiting" has no runner with that label; the runner log is
   `kubectl -n gitea-actions logs sts/gitea-runner`. More symptoms: the troubleshooting table in
   [gitea-actions.md](gitea-actions.md).

To trigger a run without a new commit, use `workflow_dispatch` (Actions page, "Run workflow"), or
the API as `kubernetes/apps/serving/bootstrap.yaml` does with the `release-bot` token.
