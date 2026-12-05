# OpenBao: unseal, self-initialization and CA

OpenBao is the cluster's secrets store (KV v2) and certificate authority (PKI with the local CA)
(REQ-009, T-013). It unseals itself on every start and configures itself on the first one, so no
one runs `bao operator init` or `bao operator unseal`, and no root token exists.

## Pieces

| Piece | Where | Role |
|-------|-------|------|
| `.secrets/openbao-unseal.key.sops` | host, git-ignored | Static seal key: 32 random bytes, stored as base64, SOPS-encrypted |
| `.secrets/openbao-admin-password.sops` | host, git-ignored | Password of the `admin` user, SOPS-encrypted, no trailing newline |
| `.secrets/tofu-state-passphrase.sops` | host, git-ignored | Passphrase (pbkdf2) that encrypts the tofu-controller OpenTofu states; stored at `secret/platform/tofu/state` at init (REQ-010) |
| `.secrets/ca.crt` + `ca.key.sops` | host, git-ignored | Local CA, imported into the PKI engine |
| `iac/openbao.tf` | OpenTofu | Decrypts the three secrets with SOPS and renders the `openbao` Namespace and the `openbao-bootstrap` Secret |
| Talos inline manifests | machine config | Create the Namespace and the Secret in the cluster |
| `kubernetes/infra-platform/openbao/` | Flux | HelmRelease: config with the `seal "static"` block and the `initialize` blocks |
| PVC `data-openbao-0` | `openebs-hostpath` | Encrypted storage (`pebbledb`) |

The `openbao-bootstrap` Secret is mounted read-only at `/openbao/bootstrap`:

| Key | File in the pod | Used for |
|-----|-----------------|----------|
| `unseal.key` | `/openbao/bootstrap/unseal.key` | Static seal (32 raw bytes: Kubernetes decodes the base64) |
| `ca-bundle.pem` | `/openbao/bootstrap/ca-bundle.pem` | CA certificate + private key, imported once |
| `admin-password` | env `BAO_ADMIN_PASSWORD` | Password of `admin`, set once |
| `tofu-state-passphrase` | env `BAO_TOFU_STATE_PASSPHRASE` | Written once to `secret/platform/tofu/state` (REQ-010) |

## How the secrets reach the pod

```mermaid
sequenceDiagram
  participant H as Host (.secrets/)
  participant T as OpenTofu
  participant N as Talos node
  participant F as Flux
  participant B as openbao-0
  H->>H: mise run secrets:init (unseal key, admin password, CA)
  T->>H: decrypt with SOPS (SOPS_AGE_KEY_FILE)
  T->>N: machine config: Namespace openbao + Secret openbao-bootstrap
  N->>N: create both as inline manifests
  F->>B: HelmRelease: StatefulSet mounting the Secret
```

The age key never leaves the host. The decrypted values do end up in the Talos machine config
and in the local OpenTofu state (`iac/terraform.tfstate`), both outside Git.

## First start: initialization

On the first start the storage is empty. OpenBao:

1. Creates the barrier and encrypts it with the static seal key (`seal "static"`, key id
   `bootstrap-1`). This is the "auto-unseal": the key that opens the barrier comes from the
   mounted file, not from people typing unseal shares.
2. Runs the `initialize` blocks in order, each request with an internal token that is revoked
   at the end (no root token is ever returned):

| Block | Requests |
|-------|----------|
| `auth` | Enable `kubernetes` auth and point it at `https://kubernetes.default.svc`; enable `userpass` |
| `admin` | Policy `admin` (everything, including `sudo`); user `admin` with the password from `BAO_ADMIN_PASSWORD` |
| `external-secrets` | Policy `external-secrets` (read `secret/data/*`, list `secret/metadata/*`; read-only since REQ-010); Kubernetes auth role `external-secrets` for the ServiceAccount `external-secrets` in namespace `external-secrets` (token TTL 1 h) |
| `cert-manager` | Policy `cert-manager` (update on `pki/sign/ai-local-test`); Kubernetes auth role `cert-manager` for the ServiceAccount `openbao-issuer` in namespace `cert-manager` (token TTL 10 min) |
| `jupyter` | Policy `jupyter` (read `secret/data/jupyter/*`, list `secret/metadata/jupyter/*`, read `secret/data/platform/datasets-db/jupyter` for its database role (REQ-004, REQ-012) and `secret/data/platform/mlflow/jupyter` for its MLflow user (REQ-014); no S3 keys; nothing else); Kubernetes auth role `jupyter` for the ServiceAccount `jupyter` in namespace `jupyter` (token TTL 1 h) |
| `prefect` | Policy `prefect` (read `secret/data/platform/rustfs/prefect` and `secret/data/platform/datasets-db/owner` only); Kubernetes auth role `prefect` for the ServiceAccount `prefect-worker` in namespace `prefect` (token TTL 1 h). REQ-011 |
| `tofu-runner` | Policy `tofu-runner` (create/read/update under `secret/data/platform/*` and `secret/metadata/platform/*`, denied on `secret/*/platform/tofu/*`; no delete); Kubernetes auth role `tofu-runner` for the ServiceAccount `tf-runner` in namespace `flux-system` (token TTL 30 min). REQ-010 |
| `secrets` | KV v2 at `secret/`; `secret/platform/tofu/state` with the OpenTofu state passphrase (from `BAO_TOFU_STATE_PASSPHRASE`, REQ-010) |
| `pki` | PKI at `pki/` (max TTL 10 years); import `ca-bundle.pem` as issuer; role `ai-local-test` (only `ai.local.test` and its subdomains, wildcards allowed, no common name required, EC P-256, max 90 days) |

Self-initialization runs **only once**: with storage already initialized, OpenBao skips it. If
a request fails, initialization stops there and OpenBao refuses to unseal that storage
(`self-initialization failed: refusing to unseal`).

## Every later start: auto-unseal

When the pod restarts (deletion, node reboot, upgrade), the storage is already initialized:

```mermaid
flowchart LR
  start["openbao-0 starts"] --> read["reads /openbao/bootstrap/unseal.key"]
  read --> open["decrypts the barrier"]
  open --> ready["Sealed false, Ready"]
  start -. "skipped: storage already initialized" .-> init["initialize blocks"]
```

Nothing runs by hand: the readiness probe turns `Ready` once OpenBao is unsealed. Changing
`BAO_ADMIN_PASSWORD` or `ca-bundle.pem` afterwards has **no effect**, because they are only read
by the self-initialization.

## Check it

```bash
# 1. Initialized and unsealed, also after a restart
mise exec -- kubectl -n openbao exec openbao-0 -- bao status   # Initialized true, Sealed false
mise exec -- kubectl -n openbao delete pod openbao-0           # then bao status again

# 2. The PKI CA is the local CA (public endpoint)
mise exec -- kubectl -n openbao exec openbao-0 -- wget -qO- http://127.0.0.1:8200/v1/pki/ca/pem > /tmp/bao-ca.pem
diff <(openssl x509 -in /tmp/bao-ca.pem -noout -fingerprint -sha256) \
     <(openssl x509 -in .secrets/ca.crt -noout -fingerprint -sha256) && echo EQUAL

# 3. Issues for ai.local.test, refuses other names (password over stdin, not in the process list)
(cd .secrets && sops decrypt --input-type json --output-type binary openbao-admin-password.sops) |
  mise exec -- kubectl -n openbao exec -i openbao-0 -- sh -c '
    read -r PW; bao login -method=userpass username=admin password="$PW" >/dev/null &&
    bao write -field=certificate pki/issue/ai-local-test common_name=x.ai.local.test ttl=1h | head -1;
    bao write pki/issue/ai-local-test common_name=example.com ttl=1h'
```

Expected: `-----BEGIN CERTIFICATE-----`, then `common name example.com not allowed by this role`.

## Admin access

UI and API: `https://bao.ai.local.test` (through the Gateway, certificate from this PKI). In the
UI choose **Method: Username**. In Chrome, first follow "Chrome / Chromium" in
[secrets.md](secrets.md) (secure DNS off, CA imported).

There is no root token. Log in as `admin` (password in `.secrets/openbao-admin-password.sops`)
with `userpass`, as in check 3. The `admin` policy can do everything, including creating new
policies and roles.

### Browse the secrets (REQ-019)

```bash
mise run bao:secrets              # pick a secret with fzf, Enter prints it
mise run bao:secrets -- mlflow    # start with the search filled in
mise run bao:secrets -- platform/mlflow/admin | grep password   # no terminal: best match
```

It logs in as `admin` (password from `.secrets/openbao-admin-password.sops`, over stdin), lists
every path under `secret/`, previews only the field names, prints the chosen secret with
`bao kv get` and revokes its token on exit. The values end up in your terminal: clear it when
you are done.

### Credentials per URL

Run these inside the pod after `bao login -method=userpass username=admin` (check 3 above):

| URL | Credentials |
| --- | --- |
| `https://bao.ai.local.test` | User `admin`; password: `(cd .secrets && sops decrypt --input-type json --output-type binary openbao-admin-password.sops)` (on the host) |
| `https://gitea.ai.local.test` | `bao kv get secret/platform/gitea/admin` |
| `https://jupyter.ai.local.test` | `bao kv get -field=token secret/platform/jupyter/token` |
| `https://rustfs.ai.local.test/rustfs/console/` | `bao kv get secret/platform/rustfs/admin` (`accesskey` / `secretkey`) |
| `https://s3.ai.local.test` | `bao kv get secret/platform/rustfs/admin` (admin) or `bao kv get secret/platform/rustfs/prefect` (Prefect worker) |
| `https://prefect.ai.local.test` | `bao kv get secret/platform/prefect/admin` (`username` / `password`) |
| `https://mlflow.ai.local.test` | Admin: `bao kv get secret/platform/mlflow/admin`; JupyterLab's user: `bao kv get secret/platform/mlflow/jupyter` |
| `https://harbor.ai.local.test` | `bao kv get secret/platform/harbor/admin` (`username` / `password`) |
| `https://serving.ai.local.test` | None: the inference API has no authentication on the local network (REQ-025) |
| `https://flux.ai.local.test` | None: read-only and anonymous (REQ-015) |
| `https://grafana.ai.local.test` | `bao kv get secret/platform/grafana/admin` (`username` / `password`) |
| `https://prometheus.ai.local.test` | None: read-only on the local network (REQ-026) |
| `https://home.ai.local.test` | None: Homepage only links the services above (REQ-018) |
| `datasets-db-rw.datasets.svc:5432` (in-cluster only, database `datasets`) | JupyterLab: `bao kv get secret/platform/datasets-db/jupyter`; read-only: `.../datasets-db/reader`; owner: `.../datasets-db/owner` |

## Changing the secrets

| Change | What to do |
|--------|------------|
| `admin` password | `bao write auth/userpass/users/admin/password password=...` as `admin`, then update `openbao-admin-password.sops` so both match |
| Static seal key | OpenBao supports rotation with `previous_key_id` / `previous_key` in the `seal "static"` block ([docs](https://openbao.org/docs/configuration/seal/static/)). Not automated here |
| The `openbao-bootstrap` Secret in the cluster | `mise run tofu:apply`, then `mise exec -- talosctl upgrade-k8s --to 1.37.3`: Talos creates new inline manifests but only updates existing objects on `upgrade-k8s` |
| Add a policy or role | Add it to an `initialize` block in `kubernetes/infra-platform/openbao/helmrelease.yaml` and re-initialize (below). Self-init is the only place roles and policies live |
| Start over (lose every secret) | Re-initialize (below) |

Do not delete `openbao-unseal.key.sops` while the PVC exists: without that key the data cannot
be unsealed.

## Re-initialize

Self-initialization only runs on empty storage, so a new `initialize` request needs a wipe.
**Every secret stored in OpenBao is lost**; the unseal key, CA and admin password in
`.secrets/` stay the same.

```bash
# 1. The new config must be live: merge it (Flux applies it), then check
mise exec -- kubectl -n openbao get cm openbao-config -o yaml | grep '<new request path>'
# 2. Wipe and start again
mise exec -- kubectl -n openbao scale sts openbao --replicas=0
mise exec -- kubectl -n openbao delete pvc data-openbao-0
mise exec -- kubectl -n openbao scale sts openbao --replicas=1
mise exec -- kubectl -n openbao exec openbao-0 -- bao status   # Initialized true, Sealed false
# 3. Rewrite the KV secrets that consumers need
```

Consumers (External Secrets) reconnect by themselves; synced Kubernetes Secrets keep their last
value until the KV entries are written again.

## External Secrets

The `ClusterSecretStore` `openbao` (`kubernetes/platform-config/external-secrets/`) lets any
namespace sync KV entries into Kubernetes Secrets. ESO logs in with Kubernetes auth as its own
ServiceAccount and can only read `secret/`:

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: example
spec:
  secretStoreRef: {kind: ClusterSecretStore, name: openbao}
  target: {name: example}
  data:
    - secretKey: password
      remoteRef: {key: myapp, property: password}   # secret/myapp, field password
```

Write the entry as `admin`: `bao kv put secret/myapp password=...`.

## Platform credentials (REQ-010)

OpenBao is the source of truth: platform credentials are **generated in OpenBao** by OpenTofu
modules that [tofu-controller](https://flux-iac.github.io/tofu-controller/) runs in the
cluster, and applications only **read** them with `ExternalSecret`.

```mermaid
flowchart LR
  tf["Terraform object<br/>(flux-system)"] --> runner["tf-runner pod<br/>OpenTofu"]
  runner -->|"role tofu-runner<br/>write-only"| bao["OpenBao<br/>secret/platform/..."]
  bao -->|"ExternalSecret"| app["App Secret<br/>(gitea, rustfs, jupyter)"]
```

| OpenBao entry | Written by (module) | Read by |
|---------------|---------------------|---------|
| `platform/gitea/admin` (`username`, `password`) | `gitea` (`apps/gitea/tofu`) | Gitea (`gitea-admin`), `gitea-users` |
| `platform/gitea/runner-token` (`token`) | `gitea` | Global runner registration token: Gitea (`GITEA_RUNNER_REGISTRATION_TOKEN`) and the runner in `gitea-actions` (`gitea-runner-token`) |
| `platform/gitea/db` (`username`, `password`) | `gitea` | CNPG `bootstrap.initdb.secret` and Gitea (`gitea-db-credentials`) |
| `platform/gitea/jupyter-user` (`username`, `password`) | `gitea-users` (`apps/gitea/tofu-users`) | `gitea-token` |
| `platform/gitea/jupyter` (`username`, `token`) | `gitea-token` (`apps/gitea/tofu-token`) | JupyterLab (`jupyter-git`) |
| `platform/gitea/release-bot-user` (`username`, `password`) | `gitea-users` | `gitea-token` |
| `platform/gitea/release-bot` (`username`, `token`) | `gitea-token` | Job `serving-image-bootstrap` (`gitea-release-bot`, REQ-030): dispatches the release workflow of `mlops/titanic` |
| `platform/tofu/state` (`passphrase`) | self-init, from `.secrets/tofu-state-passphrase.sops` | ESO only (`flux-system/tofu-state-encryption`) |
| `platform/rustfs/admin` (`accesskey`, `secretkey`) | `rustfs` (`platform-config/rustfs/tofu`) | RustFS Tenant (`rustfs-admin`) |
| `platform/jupyter/token` (`token`) | `jupyter` (`apps/jupyter/tofu`) | JupyterLab (`jupyter-token`) |
| `platform/rustfs/prefect` (`accesskey`, `secretkey`) | `rustfs` | RustFS Tenant (`rustfs-prefect`), Prefect worker with hvac (role `prefect`) |
| `platform/prefect/db` (`username`, `password`) | `prefect` (`apps/prefect/tofu`) | CNPG `bootstrap.initdb.secret` and Prefect server (`prefect-db-connection`) |
| `platform/prefect/admin` (`username`, `password`) | `prefect` | Prefect basic auth (`prefect-auth`): server, worker, registration Job |
| `platform/datasets-db/owner` (`username`, `password`) | `datasets-db` (`apps/datasets-db/tofu`) | CNPG `bootstrap.initdb.secret` (`datasets-db-owner`); Prefect worker with hvac (role `prefect`) |
| `platform/datasets-db/jupyter` (`username`, `password`) | `datasets-db` | CNPG managed role `jupyter` (`datasets-db-jupyter`); JupyterLab with hvac (role `jupyter`) |
| `platform/mlflow/db` (`username`, `password`) | `mlflow` (`apps/mlflow/tofu`) | CNPG `bootstrap.initdb.secret` and MLflow backend and auth databases (`mlflow-db-credentials`) |
| `platform/mlflow/admin` (`username`, `password`) | `mlflow` | MLflow admin (`mlflow-admin`): UI, `mlflow-users` Job |
| `platform/mlflow/jupyter` (`username`, `password`) | `mlflow` | MLflow user `jupyter`: `mlflow-users` Job (`mlflow-jupyter`), JupyterLab with hvac (role `jupyter`) |
| `platform/mlflow/serving` (`username`, `password`) | `mlflow` | MLflow user `serving` (no grant, default READ): `mlflow-users` Job (`mlflow-serving`), inference API (`mlflow-serving` in namespace `serving`) (REQ-025) |
| `platform/mlflow/flask` (`secretKey`) | `mlflow` | MLflow Flask secret key (`mlflow-flask`, chart `valuesFrom`) |
| `platform/rustfs/mlflow` (`accesskey`, `secretkey`) | `rustfs` | RustFS Tenant (`rustfs-mlflow`), MLflow artifacts (`mlflow-s3`) |
| `platform/harbor/db` (`username`, `password`) | `harbor` (`apps/harbor/tofu`) | CNPG `bootstrap.initdb.secret` and Harbor database `registry` (`harbor-db-credentials`) |
| `platform/harbor/admin` (`username`, `password`) | `harbor` | Harbor admin (`harbor-admin`, key `HARBOR_ADMIN_PASSWORD`): UI, API, projects and robot accounts |
| `platform/harbor/internal` (`secretKey`, `secret`, `CSRF_KEY`, `JOBSERVICE_SECRET`, `REGISTRY_HTTP_SECRET`) | `harbor` | Harbor encryption key and service secrets (`harbor-internal`) |
| `platform/harbor/registry` (`REGISTRY_PASSWD`, `REGISTRY_HTPASSWD`) | `harbor` | Registry user of Harbor core and jobservice (`harbor-registry-credentials`) |
| `platform/harbor/ci-robot` (`username`, `password`) | `harbor-ci` (`apps/harbor/tofu-ci`) | Harbor robot of the release pipeline (REQ-024); also Gitea org `mlops` secret `HARBOR_PASSWORD` (the password stays in that module's encrypted state, the Gitea provider has no write-only attribute) |
| `platform/harbor/pull-robot` (`username`, `password`) | `harbor-ci` | Harbor robot `cluster-pull` (pull only, project `mlops`): pods and the tag lookup in namespace `serving` (`harbor-pull`) (REQ-025) |
| `platform/grafana/admin` (`username`, `password`) | `monitoring` (`platform-config/monitoring/tofu`) | Grafana admin (`grafana-admin`) (REQ-026) |
| `platform/rustfs/harbor` (`accesskey`, `secretkey`) | `rustfs` | RustFS Tenant (`rustfs-harbor`), Harbor image and chart storage (`harbor-s3`) |
| `platform/datasets-db/serving` (`username`, `password`) | `datasets-db` | CNPG managed role `serving`, insert-only into `serving.predictions` (`datasets-db-serving`); inference API (`datasets-db-serving` in namespace `serving`) (REQ-027) |
| `platform/datasets-db/reader` (`username`, `password`) | `datasets-db` | CNPG managed role `reader` (`datasets-db-reader`); Grafana's datasource `datasets` (`grafana-datasets-reader`, REQ-027) |

**How a module writes.** Generated passwords are `ephemeral "random_password"` values written
with `vault_kv_secret_v2.data_json_wo`: they never appear in a plan or a state. Credentials read
from OpenBao by a module (the Gitea admin) use `ephemeral "vault_kv_secret_v2"`. The only values
in a state are the ones a provider needs as a regular attribute (`gitea_user.password` and the
Gitea token); those modules carry a `REQ-010 exception:` comment, enforced by
`tests/specs/req-010-tofu-controller.sh`.

**State encryption.** Every state (Secret `flux-system/tfstate-default-<name>`) is encrypted by
OpenTofu (pbkdf2 + AES-GCM, `enforced`). The runner gets the configuration as `TF_ENCRYPTION` from
the Secret `tofu-state-encryption`, rendered by ESO from `platform/tofu/state`. The passphrase
lives in `.secrets/tofu-state-passphrase.sops`: lose it and the states cannot be read.

**Who can write.** The runner role `tofu-runner` (ServiceAccount `tf-runner` in `flux-system`)
can create, read and update `secret/platform/*`, but not delete, and not touch
`secret/platform/tofu/*`. Writes are idempotent: a reconciliation with nothing new reports
`NoDrift` and leaves every value and version unchanged.

**Rotate a credential.** Increment its `data_json_wo_version` in the module and merge: the next
reconciliation writes a new value, ESO propagates it within `refreshInterval` (10 min). The app
must accept the new value too (for a database password, change it in PostgreSQL first).

**New clusters only.** A module's first write replaces whatever the entry held, so an existing
cluster moves to this flow with `mise run down` + `mise run up`.

```bash
mise exec -- kubectl -n flux-system get terraform                 # READY True, NoDrift
mise exec -- kubectl -n flux-system get secret tfstate-default-gitea -o jsonpath='{.data.tfstate}' \
  | base64 -d | gunzip | head -c 200                               # "encrypted_data", no values
```

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| `invalid username or password` for `admin` | Password stored with a trailing newline (fixed in `secrets:init`); OpenBao created the user with it | Log in inside the pod with `"$BAO_ADMIN_PASSWORD"` and reset the password, as in "Changing the secrets" |
| Pod not `Ready`, log `refusing to unseal` | A self-initialization request failed on the first start | Read the first start's log (`kubectl logs --previous` or before deleting the pod), fix the config, then start over |
| Pod stuck, `unseal.key` not found | The Secret is missing in the namespace | `mise run tofu:apply`; check `kubectl -n openbao get secret openbao-bootstrap` |

To test changes to the `initialize` blocks without touching the cluster, run the same config in
a throwaway `quay.io/openbao/openbao` container with dummy keys. Leave out `config-kubernetes`,
which needs a ServiceAccount token.
