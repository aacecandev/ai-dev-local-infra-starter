# Renovate (REQ-020)

Renovate opens pull requests that update the pinned versions of this repository: Flux charts,
container images, OpenTofu providers, the Talos, Kubernetes, Flux Operator and Cilium versions in
`iac/`, the tools in `mise.toml`, the pre-commit hooks and the GitHub Actions themselves. It runs
self-hosted in GitHub Actions (`.github/workflows/renovate.yaml`) every 6 hours, on demand
(**Actions > renovate > Run workflow**, with a dry-run option) and after a change to its config.
Nothing is merged automatically: there is no CI that runs the cluster tests on a PR, so every
update is reviewed and, when it touches the cluster, tested with a new cluster from its branch.

## Files

| File | What it holds |
| --- | --- |
| `.github/workflows/renovate.yaml` | The workflow: a GitHub App token, then `renovatebot/github-action` with a pinned Renovate version |
| `.github/renovate.json5` | Repository config: base presets, managers, the presets below |
| `.renovate/semantic.json5` | Conventional Commit messages (`feat(helm): ...`, `fix(container): ...`, `ci(actions): ...`) |
| `.renovate/labels.json5` | Labels by update type (`type/major`...) and by source (`renovate/helm`...) |
| `.renovate/groups.json5` | Versions that move together in one PR (Flux Operator, Talos, Kubernetes, Cilium, Prefect, MLflow, OpenTofu providers, GitHub Actions) |
| `.renovate/customManagers.json5` | Versions Renovate cannot find alone, marked with a `# renovate:` comment |

Inspired by [Mafyuh/iac](https://github.com/Mafyuh/iac) (`.github/renovate.json`, `.renovate/`).

### Marking a version for Renovate

Put a comment right above the line that holds it:

```hcl
# renovate: datasource=github-releases depName=siderolabs/talos
default = "v1.14.7"
```

```yaml
# renovate: datasource=docker depName=burakince/mlflow tag=3.16.0
digest: sha256:...
```

Container images in `iac/variables.tf` defaults use `# renovate: image`.

### Not updated by Renovate

`kubernetes/apps/prefect/flows/` is ignored: the worker installs `requirements.txt`, exported from
`uv.lock` with hashes, and Renovate cannot run that export. Update those pins by hand
([prefect.md](prefect.md#change-a-flow)). The Python versions in the notebooks' `%pip install`
lines and in the spec tests' `uv run --with` are also manual.

## GitHub App (one-time setup)

The workflow authenticates as a GitHub App installed only on this repository: each run gets a
token valid for one hour, and no long-lived credential exists.

1. **Create the App**: GitHub > **Settings > Developer settings > GitHub Apps > New GitHub App**.

   | Field | Value |
   | --- | --- |
   | GitHub App name | `renovate-<your-user>` (must be unique on GitHub) |
   | Homepage URL | `https://github.com/aacecandev/ai-dev-local-infra-starter` |
   | Webhook | **Active: off** (the workflow polls; no webhook URL) |
   | Where can this GitHub App be installed? | **Only on this account** |

   **Repository permissions** (everything else: No access):

   | Permission | Access | Why |
   | --- | --- | --- |
   | Contents | Read and write | Create update branches and commits |
   | Pull requests | Read and write | Open and update PRs |
   | Issues | Read and write | The Dependency Dashboard issue |
   | Workflows | Read and write | Update `.github/workflows/*.yaml` (action pins) |
   | Commit statuses | Read-only | Read the status of PR branches |
   | Checks | Read-only | Read check runs of PR branches |
   | Dependabot alerts | Read-only | Optional: security updates from vulnerability alerts |
   | Metadata | Read-only | Mandatory (set automatically) |

   Subscribe to no events. Click **Create GitHub App**.

2. **Keys**: on the App page, copy the **Client ID**, then **Private keys > Generate a private
   key** (a `.pem` file downloads).

3. **Install it**: **Install App** > your account > **Only select repositories** >
   `ai-dev-local-infra-starter`.

4. **Give the workflow the credentials** (repository **Settings > Secrets and variables >
   Actions**), or with the GitHub CLI:

   ```bash
   gh variable set RENOVATE_APP_CLIENT_ID --body '<Client ID>'
   gh secret set RENOVATE_APP_PRIVATE_KEY < ~/Downloads/<app-name>.<date>.private-key.pem
   rm ~/Downloads/<app-name>.<date>.private-key.pem   # the key now lives only in GitHub
   ```

5. **First run**: **Actions > renovate > Run workflow** with **dryRun** checked, read the log,
   then run it again without dry run. Renovate opens the **Dependency Dashboard** issue and the
   first update PRs.

Rotating the key: generate a new private key on the App page, update the secret, delete the old
key there.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| The token step fails with `Not Found` or `A JSON web token could not be decoded` | Wrong Client ID or private key, or the App is not installed on this repository |
| Renovate logs `Repository has invalid config` | Run `mise exec -- pre-commit run renovate-config-validator --all-files`; the presets are validated too |
| A version is never updated | It has no manager: add a `# renovate:` comment (see above) and check it in a dry run |
| PRs that update workflows fail with `refusing to allow a GitHub App to create or update workflow` | The App lacks the **Workflows: Read and write** permission; after changing permissions, accept them on the installation page |
