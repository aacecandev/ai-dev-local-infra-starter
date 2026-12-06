# Create a PostgreSQL database with CloudNativePG

Give your application its own PostgreSQL cluster `myapp-db` with a database `myapp`, an owner
role and, optionally, extra roles. Passwords are generated in OpenBao and reach the cluster as
Kubernetes Secrets through External Secrets. You change files in your fork; Flux applies them.

Replace `myapp` with your application name. Real examples to copy:
[`kubernetes/apps/mlflow/`](../../kubernetes/apps/mlflow/) (simplest: one owner) and
[`kubernetes/apps/datasets-db/`](../../kubernetes/apps/datasets-db/) (extra roles and schemas;
explained in [datasets-db.md](datasets-db.md)).

## Prerequisites

- A fork with Flux pointing at it, and a running cluster. The CloudNativePG operator is part of
  the `infra-platform` layer (`kubernetes/infra-platform/cloudnative-pg/`).
- An application directory `kubernetes/apps/myapp/` with its namespace and the secret mechanism
  of [create-secret.md](create-secret.md). Steps 1 and 3 below are that mechanism applied to a
  database.

## Steps

### 1. Generate the owner password in OpenBao

`kubernetes/apps/myapp/tofu/main.tf` (provider block and `terraform` block as in
`kubernetes/apps/datasets-db/tofu/main.tf`, see [create-secret.md](create-secret.md#2-create-the-value-in-openbao)):

```hcl
ephemeral "random_password" "db" {
  length  = 32
  special = false
}

# Owner of the database myapp (CNPG bootstrap.initdb.secret).
resource "vault_kv_secret_v2" "db" {
  mount = "secret"
  name  = "platform/myapp/db"
  data_json_wo = jsonencode({
    username = "app"
    password = ephemeral.random_password.db.result
  })
  data_json_wo_version = 1
}
```

The owner is named `app`, as in the existing clusters. Run the module with the `Terraform`
object shown in create-secret.md (step 2a), in `kubernetes/apps/myapp/credentials.yaml`.

### 2. Sync the owner credentials into the namespace

Also in `kubernetes/apps/myapp/credentials.yaml`. CNPG requires the Secret type
`kubernetes.io/basic-auth` (with keys `username` and `password`):

```yaml
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: myapp-db-credentials
  namespace: myapp
spec:
  refreshInterval: 10m
  secretStoreRef:
    kind: ClusterSecretStore
    name: openbao
  target:
    name: myapp-db-credentials
    template:
      type: kubernetes.io/basic-auth
  dataFrom:
    - extract:
        key: platform/myapp/db
```

### 3. Declare the cluster

`kubernetes/apps/myapp/database.yaml`, modeled on `kubernetes/apps/mlflow/database.yaml`:

```yaml
---
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: myapp-db
  namespace: myapp
spec:
  instances: 1
  bootstrap:
    initdb:
      database: myapp
      owner: app
      secret:
        name: myapp-db-credentials
  storage:
    size: 2Gi
    storageClass: openebs-hostpath
```

To create a second database in the same cluster (MLflow does this for `mlflow_auth`), add a
`Database` object:

```yaml
---
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: myapp-extra
  namespace: myapp
spec:
  name: myapp_extra
  owner: app
  cluster:
    name: myapp-db
```

### 4. Optional: more roles and schemas

For a read-only role or a role per client, follow `kubernetes/apps/datasets-db/database.yaml`:

1. Add a password in the tofu module and an `ExternalSecret` with type
   `kubernetes.io/basic-auth` for each role (`datasets-db-reader` in
   `kubernetes/apps/datasets-db/credentials.yaml`).
2. Create the role `NOLOGIN` and its grants once, in `spec.bootstrap.initdb.postInitApplicationSQL`
   (it runs only when the database is first created).
3. Give it `LOGIN` and its password with `spec.managed.roles`:

   ```yaml
   spec:
     managed:
       roles:
         - name: reader
           ensure: present
           login: true
           inherit: true
           passwordSecret:
             name: myapp-db-reader
   ```

`postInitApplicationSQL` does not run on an existing cluster: change an existing database with
SQL as its owner, or delete the cluster and its volume to bootstrap again (data is lost).

### 5. Connect from the application

The operator creates the Services `myapp-db-rw` (primary) and `myapp-db-ro`. Inside the cluster
use `myapp-db-rw.myapp.svc:5432`, database `myapp`, `sslmode=require` (CNPG serves TLS with its
own CA, so the server certificate is not verified, as in datasets-db.md). Read the credentials
from the Secret `myapp-db-credentials` (`username`, `password`) with `secretKeyRef`, as
`kubernetes/apps/mlflow/helmrelease.yaml` does.

### 6. Wire it into Flux

`kubernetes/apps/myapp/kustomization.yaml`:

```yaml
---
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - namespace.yaml
  - credentials.yaml
  - database.yaml
```

Then list `myapp` in [`kubernetes/apps/kustomization.yaml`](../../kubernetes/apps/kustomization.yaml)
and add an input to the `apps` ResourceSet in
[`kubernetes/flux/cluster/apps.yaml`](../../kubernetes/flux/cluster/apps.yaml) (see
[create-secret.md](create-secret.md#5-wire-it-into-flux)). If another application needs your
database at start, put `myapp` in its `dependsOn`.

### 7. Commit and push to your fork

```bash
git add kubernetes/apps/myapp kubernetes/apps/kustomization.yaml kubernetes/flux/cluster/apps.yaml
git commit -m "feat(myapp): PostgreSQL database with CloudNativePG"
git push origin <your-branch>
```

## Check it

```bash
mise exec -- kubectl -n flux-system get terraform myapp               # READY True
mise exec -- kubectl -n myapp get externalsecret myapp-db-credentials # SecretSynced
mise exec -- kubectl -n myapp get cluster myapp-db                    # "Cluster in healthy state"
mise exec -- kubectl -n myapp get pods                                # myapp-db-1 Running
mise exec -- kubectl -n myapp get svc myapp-db-rw
mise run bao:secrets -- platform/myapp/db                             # username / password
```

## Troubleshooting

| Symptom | Cause and fix |
|---------|---------------|
| Cluster pod stuck, Secret `myapp-db-credentials` not found | The `ExternalSecret` is not synced: the OpenBao entry or the `Terraform` object is missing |
| Role has no password | The `passwordSecret` Secret must be `kubernetes.io/basic-auth` and exist before the cluster reconciles |
| `permission denied` on a table | Default privileges only cover tables created after the bootstrap; grant as the owner (see [datasets-db.md](datasets-db.md#troubleshooting)) |
| Rotating the password | Increment `data_json_wo_version` and change the password in PostgreSQL first ([openbao.md](openbao.md#platform-credentials-req-010)) |
