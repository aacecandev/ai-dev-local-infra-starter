# Project secrets: age key, SOPS and local CA

All secret material is **project-local** and lives in `.secrets/`, which is git-ignored. Nothing here is shared with your global SOPS setup (`~/.config/sops/age/keys.txt` is never read or written).

## Create

```bash
mise run secrets:init
```

The task is idempotent: existing files are kept, never overwritten. Run it again any time.

| File | Content | Mode |
|------|---------|------|
| `.secrets/age.key` | Project age identity (private key) | 600 |
| `.secrets/.sops.yaml` | SOPS rule: encrypt to that identity | 600 |
| `.secrets/ca.crt` | Local CA certificate (public) | 644 |
| `.secrets/ca.key.sops` | Local CA private key, SOPS-encrypted | 600 |
| `.secrets/openbao-unseal.key.sops` | OpenBao static seal key (32 bytes), SOPS-encrypted | 600 |
| `.secrets/openbao-admin-password.sops` | Password of the OpenBao `admin` user, SOPS-encrypted | 600 |
| `.secrets/tofu-state-passphrase.sops` | Passphrase of the tofu-controller OpenTofu state encryption (pbkdf2), SOPS-encrypted; OpenBao stores it at `secret/platform/tofu/state` (REQ-010) |

How OpenBao uses the last two (static seal, self-initialization): [openbao.md](openbao.md).

The plaintext CA key only exists in a temporary directory during creation.

## Environment variables

Defined in [`mise.toml`](../../mise.toml) under `[env]`; mise sets them whenever you are inside the repository (shell activation or `mise exec`/`mise run`).

| Variable | Value | Used by |
|----------|-------|---------|
| `SECRETS_DIR` | `<repo>/.secrets` | `secrets:init` and later tasks |
| `SOPS_AGE_KEY_FILE` | `<repo>/.secrets/age.key` | `sops` (decryption) |
| `CA_DOMAIN` | `ai.local.test` | CA name constraint, service hostnames |

`CA_DAYS` (default `3650`) can be set in the environment to change the CA validity.

## Local CA

- EC P-256, `pathLen:0`, valid 10 years.
- **Name-constrained** to `ai.local.test` and its subdomains: even after you trust it on your host, it cannot issue certificates browsers accept for any other domain.
- Used by cert-manager for the `*.ai.local.test` wildcard (T-011) and trusted on the host by `ca:trust` (T-012).

Inspect it:

```bash
openssl x509 -in .secrets/ca.crt -noout -subject -enddate -ext nameConstraints
```

## Using SOPS

`sops` finds `.secrets/.sops.yaml` for files inside `.secrets/`:

```bash
sops decrypt --input-type json --output-type binary .secrets/ca.key.sops
sops decrypt --input-type json --output-type binary .secrets/openbao-admin-password.sops   # OpenBao admin login
```

## Backup and loss

- **Back up `.secrets/age.key`** somewhere safe (password manager). Without it, every `*.sops` file is unrecoverable.
- If it is lost: delete `.secrets/`, run `mise run secrets:init`, re-trust the new CA, and redeploy the environment.
- If only one of `ca.crt` / `ca.key.sops` exists, the task stops with an error instead of guessing; delete both and rerun.

## Test

```bash
./tests/specs/req-008-secrets-init.sh
```

Runs the task in a temporary directory (never touches the real `.secrets/`) and checks permissions, CA constraints, decryption and idempotency.

## Trust the local CA on the host

```bash
mise run ca:trust     # copies .secrets/ca.crt to /usr/local/share/ca-certificates and runs update-ca-certificates (sudo)
mise run ca:status    # read-only
mise run ca:untrust   # removes it (sudo)
```

`curl`, `git`, Python and other tools that read the system store then accept the
`*.ai.local.test` certificates without `-k`. The CA is name-constrained to `ai.local.test`, so
it cannot vouch for any other domain. Rerun `ca:trust` after regenerating the CA.

### Chrome / Chromium (Linux)

Chrome needs two extra steps, otherwise `https://bao.ai.local.test` fails:

1. **DNS.** Open `chrome://settings/security` and turn off **Use secure DNS**. With it on,
   Chrome resolves names through its own DNS-over-HTTPS provider instead of systemd-resolved,
   which does not know `ai.local.test` (`DNS_PROBE_FINISHED_NXDOMAIN`).
2. **CA.** Chrome on Linux reads its own NSS store, not the system one. Import the CA
   (`NET::ERR_CERT_AUTHORITY_INVALID` otherwise):

   ```bash
   certutil -d sql:$HOME/.pki/nssdb -A -t "C,," -n "ai-dev-local CA (ai.local.test)" -i .secrets/ca.crt
   certutil -d sql:$HOME/.pki/nssdb -L | grep ai-dev-local     # check
   certutil -d sql:$HOME/.pki/nssdb -D -n "ai-dev-local CA (ai.local.test)"   # remove
   ```

   `certutil` comes from `libnss3-tools`. Restart Chrome completely (close every window).

Firefox has the same two settings: **DNS over HTTPS** in Settings > Privacy & Security, and its
own certificate store (Settings > Certificates > View Certificates > Authorities > Import).
