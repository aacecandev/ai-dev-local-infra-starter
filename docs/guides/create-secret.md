# Create a secret for an application

Store a secret in OpenBao and deliver it to your application as a Kubernetes Secret, using
External Secrets. Nothing secret is committed to Git. You change files in your fork; Flux applies
them.

Replace `myapp` with your application name. Real examples to copy:
[`kubernetes/apps/mlflow/credentials.yaml`](../../kubernetes/apps/mlflow/credentials.yaml),
[`kubernetes/apps/mlflow/tofu/main.tf`](../../kubernetes/apps/mlflow/tofu/main.tf) and
[`kubernetes/apps/datasets-db/`](../../kubernetes/apps/datasets-db/).

## How it fits together

```text
OpenBao (KV v2, secret/)  <--  tofu-controller module (generated)   or   bao kv put (manual)
OpenBao  -->  ClusterSecretStore "openbao"  -->  ExternalSecret (ns myapp)  -->  Secret myapp-...  -->  pod
```

- **Where it lives:** OpenBao, KV v2 mounted at `secret/`. Platform and application credentials
  go under `secret/platform/<app>/...`.
- **How it reaches a namespace:** the `ClusterSecretStore` `openbao`
  ([`kubernetes/platform-config/external-secrets/clustersecretstore.yaml`](../../kubernetes/platform-config/external-secrets/clustersecretstore.yaml))
  is cluster-wide. An `ExternalSecret` in your namespace names it in `secretStoreRef`; External
  Secrets then creates the Kubernetes Secret and refreshes it every `refreshInterval`.
  The store can only read `secret/`.
- **SOPS / age:** used on the host only, for the bootstrap secrets in `.secrets/` (OpenBao
  unseal key, admin password, CA, OpenTofu state passphrase). Application secrets do not use SOPS;
  see [secrets.md](secrets.md) and [openbao.md](openbao.md).

## Prerequisites

- A fork with Flux pointing at it, and a running cluster.
- Admin access to OpenBao only for the manual path (step 2b).

## Steps

### 1. Namespace

`kubernetes/apps/myapp/namespace.yaml` (as `kubernetes/apps/datasets-db/namespace.yaml`):

```yaml
---
apiVersion: v1
kind: Namespace
metadata:
  name: myapp
  labels:
    pod-security.kubernetes.io/enforce: restricted
```

### 2. Create the value in OpenBao

Pick one.

**2a. Generated (preferred for passwords and tokens).** An OpenTofu module generates the value
inside OpenBao; it never appears in a plan or in Git. Create
`kubernetes/apps/myapp/tofu/main.tf`, modeled on `kubernetes/apps/datasets-db/tofu/main.tf`:

```hcl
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

ephemeral "random_password" "api" {
  length  = 32
  special = false
}

resource "vault_kv_secret_v2" "api" {
  mount = "secret"
  name  = "platform/myapp/api"
  data_json_wo = jsonencode({
    username = "myapp"
    password = ephemeral.random_password.api.result
  })
  data_json_wo_version = 1
}
```

Run the module with a `Terraform` object in `kubernetes/apps/myapp/credentials.yaml` (the same
object as in `kubernetes/apps/datasets-db/credentials.yaml`):

```yaml
---
apiVersion: infra.contrib.fluxcd.io/v1alpha2
kind: Terraform
metadata:
  name: myapp
  namespace: flux-system
spec:
  interval: 1h
  retryInterval: 1m
  approvePlan: auto
  path: ./kubernetes/apps/myapp/tofu
  sourceRef:
    kind: GitRepository
    name: flux-system
  runnerPodTemplate:
    spec:
      envFrom:
        - secretRef:
            name: tofu-state-encryption
```

The runner (`tofu-runner` role) can create, read and update `secret/platform/*`, not delete. To
rotate, increment `data_json_wo_version`.

**2b. Manual (a value you already have, for example an external API key).** Log in as `admin` in
the OpenBao pod, as in check 3 of [openbao.md](openbao.md#check-it), and write the entry:

```bash
(cd .secrets && sops decrypt --input-type json --output-type binary openbao-admin-password.sops) |
  mise exec -- kubectl -n openbao exec -i openbao-0 -- sh -c '
    read -r PW; bao login -method=userpass username=admin password="$PW" >/dev/null &&
    bao kv put secret/platform/myapp/api token=REPLACE_ME'
```

Manual entries are lost if OpenBao is [re-initialized](openbao.md#re-initialize).

### 3. Sync it into the namespace

Add to `kubernetes/apps/myapp/credentials.yaml`:

```yaml
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: myapp-api
  namespace: myapp
spec:
  refreshInterval: 10m
  secretStoreRef:
    kind: ClusterSecretStore
    name: openbao
  target:
    name: myapp-api
  dataFrom:
    - extract:
        key: platform/myapp/api
```

`extract` copies every field of the entry as a key of the Secret. To pick or rename fields, use
`data` with `remoteRef` (example in [openbao.md](openbao.md#external-secrets)) or a `template`
(`mlflow-s3` in `kubernetes/apps/mlflow/credentials.yaml`). For a database role add
`target.template.type: kubernetes.io/basic-auth`, as `datasets-db-owner` does.

### 4. Use it in the pod

```yaml
env:
  - name: MYAPP_PASSWORD
    valueFrom:
      secretKeyRef:
        name: myapp-api
        key: password
```

### 5. Wire it into Flux

1. `kubernetes/apps/myapp/kustomization.yaml`:

   ```yaml
   ---
   apiVersion: kustomize.config.k8s.io/v1beta1
   kind: Kustomization
   resources:
     - namespace.yaml
     - credentials.yaml
   ```

   The `tofu/` directory is not listed: only the `Terraform` object reads it.

2. List the directory in [`kubernetes/apps/kustomization.yaml`](../../kubernetes/apps/kustomization.yaml)
   (`- myapp`).
3. Add an input to the `apps` ResourceSet in
   [`kubernetes/flux/cluster/apps.yaml`](../../kubernetes/flux/cluster/apps.yaml):

   ```yaml
       - name: myapp
         dependsOn: []
   ```

   Every application already waits for `platform-config`; list others in `dependsOn` only if
   `myapp` needs them.

### 6. Commit and push to your fork

```bash
git add kubernetes/apps/myapp kubernetes/apps/kustomization.yaml kubernetes/flux/cluster/apps.yaml
git commit -m "feat(myapp): secret from OpenBao"
git push origin <your-branch>
```

If a pod outside this namespace must read the entry directly with hvac (as JupyterLab does), it
needs an OpenBao policy and role, which only exist in the `initialize` blocks of
`kubernetes/infra-platform/openbao/helmrelease.yaml` (see
[openbao.md](openbao.md#changing-the-secrets)). The `ExternalSecret` path above needs neither.

## Check it

```bash
mise exec -- kubectl -n flux-system get terraform myapp               # 2a only: READY True
mise exec -- kubectl -n myapp get externalsecret myapp-api            # SecretSynced
mise exec -- kubectl -n myapp get secret myapp-api -o jsonpath='{.data.password}' | base64 -d; echo
mise run bao:secrets -- platform/myapp/api                            # same value, from OpenBao
```

`mise run bao:secrets` logs in as `admin`, lets you pick an entry with fzf and prints it
(see [openbao.md](openbao.md#browse-the-secrets-req-019)). The values end up in your terminal:
clear it afterwards.

## Troubleshooting

| Symptom | Cause and fix |
|---------|---------------|
| `SecretSyncedError`, key not found | The OpenBao path in `remoteRef.key` / `extract.key` has no entry: check the `Terraform` object (2a) or the `bao kv put` (2b) |
| Value changed in OpenBao, Secret did not | Wait up to `refreshInterval` (10 min); pods do not restart by themselves |
| `Terraform` object not ready | `kubectl -n flux-system describe terraform myapp` shows the plan or apply error |
