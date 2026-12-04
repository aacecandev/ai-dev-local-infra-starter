# Getting started: mise and the project toolchain

This project pins its tools in [`mise.toml`](../../mise.toml). Everything below installs **per user and per project**: no `sudo`, no system packages, no global tool versions.

## 1. Install mise (user-local)

```bash
curl https://mise.run | sh
```

This installs a single binary to `~/.local/bin/mise`. Verify:

```bash
~/.local/bin/mise --version
```

Other methods (Homebrew, distro packages) are listed in the [mise installation docs](https://mise.jdx.dev/installing-mise.html); avoid system-wide installs for this project.

## 2. Activate mise in your shell

Add one line to your shell rc file, then open a new shell:

| Shell | File | Line |
|-------|------|------|
| bash | `~/.bashrc` | `eval "$(~/.local/bin/mise activate bash)"` |
| zsh | `~/.zshrc` | `eval "$(~/.local/bin/mise activate zsh)"` |
| fish | `~/.config/fish/config.fish` | `~/.local/bin/mise activate fish \| source` |

Activation puts the pinned tool versions on `PATH` **only while you are inside this repository**.

## 3. Install the project tools (local mode)

From the repository root:

```bash
mise trust     # allow this repo's mise.toml (once)
mise install   # install the versions pinned in mise.toml
```

- Binaries are stored under `~/.local/share/mise/installs/`, owned by your user.
- They are used only in this directory tree, selected by `mise.toml`.
- Do **not** run `mise use -g` / `mise use --global`: that changes your global defaults in `~/.config/mise/config.toml`.

## 4. Verify

```bash
./tests/specs/req-001-toolchain.sh
```

Every line must start with `ok`. Without shell activation, prefix commands with `mise exec --`, e.g. `mise exec -- kubectl version --client`.

## Updating a tool

1. Change the version in `mise.toml`.
2. Run `mise install`.
3. Run `./scripts/run.sh test`.

## Uninstalling

```bash
mise uninstall --project   # inside the repo: removes only the versions this mise.toml requests
```

Do not use `mise uninstall --all` without a tool name: it removes every tool mise has installed.

To remove mise entirely: delete `~/.local/bin/mise`, `~/.local/share/mise`, `~/.config/mise`, and the activation line from your shell rc file.

## Git hooks

```bash
mise run pre-commit:install
```

Every commit then runs, from `.pre-commit-config.yaml`:

- **gitleaks** on the staged changes (`gitleaks git --staged --redact`): blocks the commit if it
  contains a secret. Known false positives in history are listed by fingerprint in
  `.gitleaksignore`. Files under `.secrets/` and the OpenTofu state are git-ignored, so they never
  reach this check.
- **renovate-config-validator**: validates a Renovate config when one is added.

- **ruff** (`ruff check --fix` and `ruff format`) on Python files and notebooks; settings in
  `ruff.toml`. Code blocks in the Markdown docs are not touched.
- **shellcheck** on shell scripts (the spec tests in `tests/specs/`).
- **yamllint** (`--strict`) on YAML; rules in `.yamllint.yaml` (lines up to 140 characters, a
  `---` at the start of each file).
- **tofu fmt** (check only) on `.tf` and `.tftest.hcl` files; run `mise exec -- tofu fmt -recursive`
  to fix them.

ruff fixes files in place: when it changes something the commit stops, so review and stage the
fix, then commit again. Run all hooks by hand with `mise exec -- pre-commit run --all-files`.

## Next: project secrets

Run `mise run secrets:init` and read [secrets.md](secrets.md).

## Next: the cluster

Run `mise run tofu:init && mise run tofu:apply` and read [vm-infrastructure.md](vm-infrastructure.md).
