# Create an S3 bucket and its credentials

Add a RustFS bucket `myapp` for your application, with its own S3 user, a policy that limits
that user to the bucket, and credentials that reach the application as a Kubernetes Secret.
You change files in your fork; Flux applies them.

Replace `myapp` with your application name. The real examples to copy are the buckets `datasets`,
`mlflow` and `harbor` in [`kubernetes/platform-config/rustfs/`](../../kubernetes/platform-config/rustfs/).

## How it fits together

```text
tofu module (platform-config/rustfs/tofu)  -->  OpenBao secret/platform/rustfs/myapp
OpenBao  -->  ExternalSecret rustfs-myapp (ns rustfs)  -->  Tenant spec.users[myapp].credsSecret
OpenBao  -->  ExternalSecret myapp-s3 (ns myapp)       -->  your pod (AWS_* variables)
```

The password is generated in OpenBao by OpenTofu and never written in Git. Details of that flow:
[openbao.md](openbao.md#platform-credentials-req-010).

## Prerequisites

- A fork of this repository, with Flux pointing at it, and a running cluster.
- An application directory `kubernetes/apps/myapp/` with its namespace, wired into Flux as in
  [create-secret.md](create-secret.md#5-wire-it-into-flux).

## Steps

### 1. Generate the access keys in OpenBao

In [`kubernetes/platform-config/rustfs/tofu/main.tf`](../../kubernetes/platform-config/rustfs/tofu/main.tf)
add a password and a secret next to the existing ones (`mlflow`, `harbor`). The RustFS Operator
needs an access key of at least 8 characters:

```hcl
# User myapp, policy myapp-rw: storage of myapp.
ephemeral "random_password" "myapp" {
  length  = 40
  special = false
}

resource "vault_kv_secret_v2" "myapp" {
  mount = "secret"
  name  = "platform/rustfs/myapp"
  data_json_wo = jsonencode({
    accesskey = "myapp-storage"
    secretkey = ephemeral.random_password.myapp.result
  })
  data_json_wo_version = 1
}
```

The runner role `tofu-runner` can write anything under `secret/platform/*`, so no policy change is
needed. To rotate later, increment `data_json_wo_version`.

### 2. Add the bucket, policy and user to the Tenant

In [`kubernetes/platform-config/rustfs/tenant.yaml`](../../kubernetes/platform-config/rustfs/tenant.yaml)
add three entries to the `rustfs` Tenant (same shape as `mlflow`):

```yaml
spec:
  policies:
    - name: myapp-rw
      document:
        configMapKeyRef:
          name: rustfs-myapp-rw
          key: policy.json
  users:
    - name: myapp
      credsSecret:
        name: rustfs-myapp
      policies:
        - myapp-rw
  buckets:
    - name: myapp
```

Add the policy document as a ConfigMap in the same file, next to `rustfs-mlflow-rw`:

```yaml
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: rustfs-myapp-rw
  namespace: rustfs
data:
  policy.json: |
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Action": ["s3:ListBucket", "s3:GetBucketLocation"],
          "Resource": ["arn:aws:s3:::myapp"]
        },
        {
          "Effect": "Allow",
          "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"],
          "Resource": ["arn:aws:s3:::myapp/*"]
        }
      ]
    }
```

Keep the existing `datasets-rw`, `mlflow-rw` and `harbor-rw` entries: you add to the lists. If
your client also lists multipart uploads (Harbor does), add `s3:ListBucketMultipartUploads` to
the first statement, as in `rustfs-harbor-rw`.

### 3. Sync the user's keys into the `rustfs` namespace

In [`kubernetes/platform-config/rustfs/admin-credentials.yaml`](../../kubernetes/platform-config/rustfs/admin-credentials.yaml)
add the Secret the Tenant reads (`credsSecret` above):

```yaml
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: rustfs-myapp
  namespace: rustfs
spec:
  refreshInterval: 10m
  secretStoreRef:
    kind: ClusterSecretStore
    name: openbao
  target:
    name: rustfs-myapp
  dataFrom:
    - extract:
        key: platform/rustfs/myapp
```

`rustfs/kustomization.yaml` already lists both files: nothing to add there. Tofu module
`rustfs` (also in `admin-credentials.yaml`) already runs `./kubernetes/platform-config/rustfs/tofu`,
so it picks up your new secret.

### 4. Give the application the keys

In your app directory (for example `kubernetes/apps/myapp/credentials.yaml`) add an
`ExternalSecret` in the app namespace that reads the same OpenBao entry and renames the keys, as
[`kubernetes/apps/mlflow/credentials.yaml`](../../kubernetes/apps/mlflow/credentials.yaml) does
(`mlflow-s3`):

```yaml
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: myapp-s3
  namespace: myapp
spec:
  refreshInterval: 10m
  secretStoreRef:
    kind: ClusterSecretStore
    name: openbao
  target:
    name: myapp-s3
    template:
      data:
        AWS_ACCESS_KEY_ID: "{{ .accesskey }}"
        AWS_SECRET_ACCESS_KEY: "{{ .secretkey }}"
  dataFrom:
    - extract:
        key: platform/rustfs/myapp
```

Reference `myapp-s3` from the pod (`envFrom` or `secretKeyRef`). Point the client at
`http://rustfs-io.rustfs.svc:9000` (in-cluster S3 endpoint) with region `us-east-1`
(see `MLFLOW_S3_ENDPOINT_URL` and `AWS_DEFAULT_REGION` in
[`kubernetes/apps/mlflow/helmrelease.yaml`](../../kubernetes/apps/mlflow/helmrelease.yaml)).

Add `credentials.yaml` to the `resources` of `kubernetes/apps/myapp/kustomization.yaml`.

### 5. Commit and push to your fork

```bash
git add kubernetes/platform-config/rustfs kubernetes/apps/myapp
git commit -m "feat(myapp): RustFS bucket and credentials"
git push origin <your-branch>
```

Merge to the branch Flux follows. The `platform-config` layer applies the Tenant change, the
tofu module and the ExternalSecret; `myapp` waits for `platform-config`.

## Check it

```bash
mise exec -- kubectl -n flux-system get terraform rustfs              # READY True
mise exec -- kubectl -n rustfs get externalsecret rustfs-myapp        # SecretSynced
mise exec -- kubectl -n myapp get externalsecret myapp-s3             # SecretSynced
mise exec -- kubectl -n rustfs get tenant rustfs                      # no error state
mise run bao:secrets -- platform/rustfs/myapp                         # accesskey / secretkey
```

Browse the bucket in the console, `https://rustfs.ai.local.test/rustfs/console/`, with the admin
keys from `mise run bao:secrets -- platform/rustfs/admin`.

## Troubleshooting

| Symptom | Cause and fix |
|---------|---------------|
| `rustfs-myapp` stays `SecretSyncedError` | The OpenBao entry does not exist yet: check `kubectl -n flux-system get terraform rustfs` and its runner logs |
| Tenant reports an error after the change | Policy name in `spec.users[].policies` must match an entry in `spec.policies`, and its ConfigMap must exist |
| `AccessDenied` from the app | The ARN in the policy does not match the bucket name |
