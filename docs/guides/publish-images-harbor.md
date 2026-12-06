# Publish a container image to Harbor

Harbor (`https://harbor.ai.local.test`) is the registry. Images are built in the cluster by Kaniko
inside a Gitea Actions job (no Docker daemon) and pulled by pods with a pull-only robot account.
This guide publishes an image `myapp`.

## Prerequisites

- A Gitea repository with Actions ([create-gitea-repository.md](create-gitea-repository.md),
  [create-gitea-workflow.md](create-gitea-workflow.md)).
- Harbor healthy: `flux get ks harbor`, and `kubectl -n flux-system get terraform harbor harbor-ci`.
- The host trusts the local CA (`mise run ca:trust`).

## The shortest path: the release pipeline

`.gitea/workflows/release.yaml` already builds every `images/<name>/Dockerfile` on a release and
pushes `harbor.ai.local.test/mlops/<name>:<version>`, using the robot `gitea-ci`. If your image
fits project `mlops`, you only add a Dockerfile:

1. Create `images/myapp/Dockerfile` in the Gitea repository that has the workflow (for
   `mlops/titanic`, a copy of this repository). Model it on `images/serving/Dockerfile`: a pinned
   base image, a non-root `USER`, no secrets.
2. Push a releasable commit (`feat:` or `fix:`) to `main`. Versions and the "no new commit, no
   run" rules are in [gitea-actions.md](gitea-actions.md).

The steps below are for a separate project, robot or workflow.

## 1. Harbor project and robot accounts

Harbor objects are OpenTofu in `kubernetes/apps/harbor/tofu-ci/main.tf`, applied by the
Terraform object `harbor-ci` (`kubernetes/apps/harbor/credentials.yaml`, which depends on `harbor`
and `gitea-repos`). Add, modeled on `harbor_project.mlops` and the `ci` robot:

```hcl
resource "harbor_project" "myapp" {
  name   = "myapp"
  public = false
}

# Harbor robot secrets need an upper-case letter, a lower-case letter and a digit.
resource "random_password" "myapp_robot" {
  length      = 40
  special     = false
  min_upper   = 1
  min_lower   = 1
  min_numeric = 1
}

resource "harbor_robot_account" "myapp_ci" {
  name              = "myapp-ci"
  description       = "myapp image builds"
  level             = "project"
  secret_wo         = random_password.myapp_robot.result
  secret_wo_version = 1
  permissions {
    kind      = "project"
    namespace = harbor_project.myapp.name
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

resource "vault_kv_secret_v2" "myapp_ci_robot" {
  mount = "secret"
  name  = "platform/harbor/myapp-ci-robot"
  data_json_wo = jsonencode({
    username = harbor_robot_account.myapp_ci.full_name
    password = random_password.myapp_robot.result
  })
  data_json_wo_version = 1
}

resource "gitea_org_actions_variable" "myapp_harbor_username" {
  org           = "myorg"
  variable_name = "MYAPP_HARBOR_USERNAME"
  value         = harbor_robot_account.myapp_ci.full_name
}

resource "gitea_org_actions_secret" "myapp_harbor_password" {
  org          = "myorg"
  secret_name  = "MYAPP_HARBOR_PASSWORD"
  secret_value = random_password.myapp_robot.result
}
```

The full name of a robot is `robot$<project>+<name>`, with a `$`: it only travels in environment
variables. The push robot is not used to pull in the cluster: the `cluster-pull` robot in the same
file is pull-only, in project `mlops`. For a new project add a second pull robot, copying
`harbor_robot_account.pull` with `namespace = harbor_project.myapp.name`. Its secret is
`ephemeral "random_password"`, so it never enters the state.

## 2. Build with Kaniko

Copy the `build` job of `.gitea/workflows/release.yaml` into `.gitea/workflows/image.yaml` of the
application repository. The parts that matter:

```yaml
name: image
on:
  push:
    tags: ["v*"]
jobs:
  build:
    runs-on: kaniko
    # The Kaniko debug image has busybox sh, no bash.
    defaults:
      run:
        shell: sh
    steps:
      - name: Harbor credentials for Kaniko
        env:
          HARBOR_USERNAME: ${{ vars.MYAPP_HARBOR_USERNAME }}
          HARBOR_PASSWORD: ${{ secrets.MYAPP_HARBOR_PASSWORD }}
        run: |
          auth="$(printf '%s:%s' "$HARBOR_USERNAME" "$HARBOR_PASSWORD" | base64 | tr -d '\n')"
          mkdir -p /kaniko/.docker
          printf '{"auths":{"harbor.ai.local.test":{"auth":"%s"}}}' "$auth" >/kaniko/.docker/config.json
      # No checkout: Kaniko clones the pushed commit from Gitea itself (git context).
      - name: Build and push
        uses: https://github.com/osscontainertools/kaniko-action@ceb92e98221fffab4125600c76fffa6eda8ac17d # v1.1.0
        with:
          context: .
          destination: harbor.ai.local.test/myapp/myapp:${{ github.ref_name }}
          provenance: "false"
```

Job pods trust the local CA already (`SSL_CERT_DIR`), so push and clone verify TLS. Docker and
`docker://` steps do not exist on this runner. Pin the Dockerfile base by digest and keep secrets
out of the image.

## 3. Pull from the cluster

Pods need `imagePullSecrets`. Copy `kubernetes/apps/serving/credentials.yaml` (`harbor-pull`) into
your application's namespace, pointing at the pull robot's OpenBao path:

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: harbor-pull
  namespace: myapp
spec:
  refreshInterval: 10m
  secretStoreRef:
    kind: ClusterSecretStore
    name: openbao
  target:
    name: harbor-pull
    template:
      type: kubernetes.io/dockerconfigjson
      data:
        .dockerconfigjson: '{"auths":{"harbor.ai.local.test":{"auth":"{{ printf "%s:%s" .username .password | b64enc }}"}}}'
  dataFrom:
    - extract:
        key: platform/harbor/pull-robot   # mlops project; your own robot's path for another project
```

Then in the pod spec:

```yaml
spec:
  imagePullSecrets:
    - name: harbor-pull
  containers:
    - name: myapp
      image: harbor.ai.local.test/mlops/myapp:1.0.0
```

Nodes trust the local CA through a Talos `TrustedRootsConfig`, so containerd pulls from
`harbor.ai.local.test` ([serving.md](serving.md)). To follow new tags without commits, see the
`ResourceSetInputProvider` in `kubernetes/apps/serving/image.yaml` and the `ResourceSet` in
`kubernetes/apps/serving/resourceset.yaml`.

## 4. Flux wiring and push

A new application directory is registered in two files ([add-service.md](add-service.md)):
`kubernetes/apps/kustomization.yaml` and an input in `kubernetes/flux/cluster/apps.yaml`
(`dependsOn: [harbor]`). Harbor changes themselves (step 1) need no registration.

```bash
git switch -c feat/harbor-myapp
git add kubernetes/apps
git commit -m "feat(harbor): project and robot for myapp"
git push -u origin feat/harbor-myapp
```

Merge into `main` of the fork, then push the Dockerfile and workflow to the Gitea repository.

## Check it

```bash
kubectl -n flux-system get terraform harbor-ci            # READY True
mise run bao:secrets -- platform/harbor/myapp-ci-robot    # robot user and password
kubectl -n myapp get secret harbor-pull
```

- Run page of the `image` workflow: `https://gitea.ai.local.test/myorg/myapp/actions`; job pod:
  `kubectl -n gitea-actions get pods -w`.
- The image: `https://harbor.ai.local.test/harbor/projects`, or
  `curl --cacert .secrets/ca.crt -u admin https://harbor.ai.local.test/api/v2.0/projects/myapp/repositories/myapp/artifacts?with_tag=true`.
- A pod that cannot pull shows `ImagePullBackOff`: `kubectl -n myapp describe pod <pod>` (wrong
  robot path, missing `imagePullSecrets`, or a tag that does not exist).
