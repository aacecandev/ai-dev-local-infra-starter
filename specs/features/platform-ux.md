# Flux Web UI, JupyterLab dark theme and the Gitea titanic repository (REQ-015..REQ-017)

Branch `feature/REQ-015-platform-ux`; delivery `ask-on-risk`; runner `./scripts/run.sh test` (spec tests `tests/specs/*.sh`, `mise run tofu:test` for `iac/`).

## Specs

- **S1** (translated) "Flux web UI installation: https://fluxoperator.dev/docs/web-ui/standalone-install/". User decision (2026-12-04): standalone, anonymous, read-only (no actions); UI at `https://flux.ai.local.test`; the operator's embedded UI is disabled.
- **S2** (translated) "Jupyter customization: dark interface". JupyterLab starts with the dark theme by default (a user can still switch it).
- **S3** (translated) "Gitea: creation of the titanic repo (https://registry.terraform.io/providers/go-gitea/gitea/latest/docs/resources/repository) and other resources that may be useful". User decision (2026-12-04): organization `mlops` owns `mlops/titanic`; `jupyter` is a collaborator with write access.
- **S4** Assumptions for S3 ("other useful resources"): the repository is created with a README, a Python `.gitignore` and `main` as default branch; `main` is protected against force pushes and deletion (direct pushes stay allowed, JupyterLab is the only writer). Managed by a tofu-controller module with the provider already pinned (`go-gitea/gitea` 0.8.1), as the other Gitea modules.

## Tasks

| ID | Specs | Task | Route | Status | Commit |
| --- | --- | --- | --- | --- | --- |
| T-049 | S1 | Flux Web UI standalone (`flux-operator` chart 0.64.0, `web.serverOnly`), HTTPRoute `flux.ai.local.test`; operator's embedded UI off (`WEB_SERVER_PORT=0` patched into `install.yaml`); tests; docs | inline | done | see L3 |
| T-050 | S2 | JupyterLab dark theme by default (`overrides.json` in the application settings directory); tests; docs | inline | done | see L4 |
| T-051 | S3, S4 | Gitea org `mlops`, repository `mlops/titanic`, collaborator `jupyter` (write), branch protection on `main`; tofu module; tests; docs | inline | done | see L5 |
| T-052 | S1-S4 | Live check on a new cluster | inline | done | see L8 |

## Log

- **L1** (2026-12-04, translated) "now we continue with that, first: Flux web UI installation (link); Jupyter customization: dark interface; Gitea creation of the titanic repo (link) and other resources that may be useful".
- **L2** Findings: Flux Operator v0.64.0 (`install.yaml`) already serves the Web UI on 9080 from the operator, which is bound to cluster-admin; the standalone chart runs it as `flux-web` with a read-only ServiceAccount (`get/list/watch` on everything plus impersonation). The operator reads `WEB_SERVER_PORT` (the chart sets it to 0 when the UI is off). JupyterLab reads defaults from `/opt/conda/share/jupyter/lab/settings/overrides.json` (the directory does not exist in the images).
- **L3** T-049: `tofu test` 16 passed; the new assert (inline manifest `flux-operator` contains `WEB_SERVER_PORT=0`) fails without the patch (RED observed). The anchor appears exactly once in the real v0.64.0 `install.yaml`; a postcondition fails the plan if a future manifest changes it (the HTTP mocks of every test file now carry the anchor). Spec test `req-015-flux-web.sh` 10 ok (written with the manifests; RED not observed separately). Server-side dry run of the manifests OK.
- **L4** T-050: `overrides.json` mounted as `/opt/conda/share/jupyter/lab/settings`. Checked in `quay.io/jupyter/scipy-notebook:2026-11-29` with a running JupyterLab: the themes plugin default becomes `JupyterLab Dark` (no user setting), and a user switch to `JupyterLab Light` (settings API PUT 204) is kept. Spec checks in `req-003-jupyter.sh`: RED 2 FAIL without the wiring, GREEN after. (`req-004-rustfs.sh` was also fixed in 341374d: it rejected any HelmRelease in platform-config, now it looks for the RustFS chart by name.)
- **L5** T-051: module applied against a local Gitea 1.25.4 (admin and jupyter users created with the CLI): 4 resources; repo `mlops/titanic` private, default branch `main`, files `.gitignore` and `README.md`; `jupyter` permission `write`. A second plan first showed drift (`ignore_whitespace_conflicts`, `migration_mirror_interval` provider defaults); pinned/ignored, then the second plan exits 0. As `jupyter`: clone and push to `main` work, force push rejected ("branch main is protected from force push"), deleting `main` rejected. Spec test `req-017-gitea-titanic.sh` 15 ok.
- **L6** Native review of T-049..T-051: consent declined by the user; covered by tofu tests, spec tests and the local Gitea/JupyterLab checks.
- **L7** (2026-12-05) Live: `https://flux.ai.local.test` answered "upstream connect error ... connection timeout". `cilium monitor --type drop` showed "Policy denied" for identity `ingress` -> flux-web:9080: Flux installs `allow-egress` in flux-system, which admits ingress only from pods of the same namespace. Fix: CiliumNetworkPolicy `flux-web-from-gateway` (fromEntities ingress, port 9080 only); spec checks added.
- **L8** (2026-12-05) T-052 live check on a new cluster from this branch (after 97213d0): `https://flux.ai.local.test` 200; a reconcile action through the UI API answers 405 "User actions are disabled"; the operator has `WEB_SERVER_PORT=0` and its pod no longer answers on 9080. JupyterLab: overrides mounted, themes default `JupyterLab Dark`, no user setting. Gitea: from the JupyterLab pod (credential helper, no password typed) `git clone https://gitea.ai.local.test/mlops/titanic.git` gives `.gitignore` and `README.md`, a push to `main` works, a force push is rejected (pre-receive hook declined). Terraform `gitea-repos` reports `TerraformPlannedNoChanges` (no drift in the cluster); it and `gitea-token` were briefly `DependencyNotReady` while `gitea-users` reconciled the new revision.
