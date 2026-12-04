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
| `external-secrets` | Policy `external-secrets` (read `secret/data/*`, list `secret/metadata/*`; create/update only under `secret/data/platform/*` and `secret/metadata/platform/*`); Kubernetes auth role `external-secrets` for the ServiceAccount `external-secrets` in namespace `external-secrets` (token TTL 1 h) |
| `cert-manager` | Policy `cert-manager` (update on `pki/sign/ai-local-test`); Kubernetes auth role `cert-manager` for the ServiceAccount `openbao-issuer` in namespace `cert-manager` (token TTL 10 min) |
| `jupyter` | Policy `jupyter` (read `secret/data/jupyter/*`, list `secret/metadata/jupyter/*`; nothing else); Kubernetes auth role `jupyter` for the ServiceAccount `jupyter` in namespace `jupyter` (token TTL 1 h) |
| `tofu-runner` | Policy `tofu-runner` (create/read/update under `secret/data/platform/*` and `secret/metadata/platform/*`, denied on `secret/*/platform/tofu/*`; no delete); Kubernetes auth role `tofu-runner` for the ServiceAccount `tf-runner` in namespaces `gitea`, `rustfs`, `jupyter` (token TTL 30 min). REQ-010 |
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

## Credentials written by the platform

Credentials generated in the cluster are copied into OpenBao with a `PushSecret`, under
`secret/platform/` (the only path External Secrets can write):

| Kubernetes Secret | OpenBao entry |
|-------------------|---------------|
| `gitea/gitea-admin` (`username`, `password`) | `secret/platform/gitea/admin` |
| `gitea/gitea-db-app` (CloudNativePG: `username`, `password`, `dbname`, `host`, `uri`, ...) | `secret/platform/gitea/db` |
| `rustfs/rustfs-admin` (`accesskey`, `secretkey`) | `secret/platform/rustfs/admin` |
| `rustfs/rustfs-jupyter` (`accesskey`, `secretkey`; RustFS user `jupyter`) | `secret/platform/rustfs/jupyter` |

`updatePolicy: IfNotExists` never overwrites an entry that already exists, and
`deletionPolicy: None` keeps the entry when the `PushSecret` is removed. ESO also writes custom
metadata (`managed-by: external-secrets`), which is why its policy covers
`secret/metadata/platform/*` too. After a re-initialization the entries are written again
within the `PushSecret` refresh interval (1 h), or at once with
`kubectl -n <ns> annotate pushsecret <name> force-sync=$(date +%s) --overwrite`.

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| `invalid username or password` for `admin` | Password stored with a trailing newline (fixed in `secrets:init`); OpenBao created the user with it | Log in inside the pod with `"$BAO_ADMIN_PASSWORD"` and reset the password, as in "Changing the secrets" |
| Pod not `Ready`, log `refusing to unseal` | A self-initialization request failed on the first start | Read the first start's log (`kubectl logs --previous` or before deleting the pod), fix the config, then start over |
| Pod stuck, `unseal.key` not found | The Secret is missing in the namespace | `mise run tofu:apply`; check `kubectl -n openbao get secret openbao-bootstrap` |

To test changes to the `initialize` blocks without touching the cluster, run the same config in
a throwaway `quay.io/openbao/openbao` container with dummy keys. Leave out `config-kubernetes`,
which needs a ServiceAccount token.
