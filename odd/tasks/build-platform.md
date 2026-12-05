# Build platform: Harbor, Gitea Actions in Kubernetes mode, semantic versioning (REQ-022..REQ-025)

Branch `feature/REQ-022-build-platform`; delivery `ask-on-risk`; runner `./scripts/run.sh test`.

## Specs

- **S1** (translated) "For task 4 we will need to build images and possibly publish Helm charts, so we need: Harbor (https://github.com/goharbor/harbor-helm/blob/v1.19.4/values.yaml) + (https://docs.rustfs.com/en/developer/integration/registry/harbor) with storage set to S3 (RustFS) and the credentials in OpenBao".
- **S2** (translated) "Gitea Actions (https://gitea.com/gitea/helm-actions/src/tag/v0.1.4/values.yaml) and a runner token would have to be created; I do not know if OpenTofu can do it". User decisions (2026-12-05): no Docker-in-Docker; "I want the runner in Kubernetes mode" (each job in its own pod, `kubernetes://` labels).
- **S3** (translated) "A pipeline file that implements semantic versioning".
- **S4** (translated) "The code of this titanic repository should be a clone of what is on GitHub", with the `gitea_repository` migration example the user pasted; user decision: the source is this same repository (github.com/aacecandev/ai-dev-local-infra-starter, public).
- **S5** Findings that shape the design: the `go-gitea/gitea` provider has no runner resource, but Gitea accepts a pre-shared global registration token (`GITEA_RUNNER_REGISTRATION_TOKEN_FILE`), so the token is generated in OpenBao by tofu like every other credential; the `helm-actions` chart only supports a privileged DinD sidecar, so the Kubernetes-mode runner uses its own manifests (runner 5.x/6.x, ServiceAccount allowed to manage job pods); buildah cannot build without `CAP_SYS_ADMIN` or an unconfined seccomp profile (tested), Kaniko (`ghcr.io/osscontainertools/kaniko`, maintained fork) builds and pushes as root without privileges (tested), so job pods run in a `baseline` namespace. User decision (2026-12-05, translated): "use osscontainertools/kaniko-action for the build pipeline" (composite action, pinned by commit SHA, job container `ghcr.io/osscontainertools/kaniko:<version>-debug`, Docker actions are not available in Kubernetes mode).

## Tasks

| ID | Specs | Task | Route | Status | Commit |
| --- | --- | --- | --- | --- | --- |
| T-061 | S1 | Harbor (chart 1.19.4): S3 storage in RustFS bucket `harbor` (own user), CNPG database, internal Redis, Trivy off, every secret from OpenBao, HTTPRoute `harbor.ai.local.test`, Homepage button; tests; docs | inline | done (live in T-065) | see L4 |
| T-062 | S2, S5 | Gitea Actions on; global runner token from OpenBao; runner in Kubernetes mode (namespace `gitea-actions`, baseline); tests; docs | inline | done (live in T-065) | see L5 |
| T-063 | S4 | `mlops/titanic` becomes a migration of this GitHub repository | inline | pending | |
| T-064 | S3 | `.gitea/workflows/release.yaml`: semantic version from Conventional Commits, tag + release, build with `osscontainertools/kaniko-action` pushed to Harbor; tests; docs | inline | pending | |
| T-065 | S1-S5 | Live check on a new cluster | inline | pending | |

## Log

- **L1** (2026-12-05, translated) "for task 4 we will need to build images and possibly publish Helm charts, so we need 2 components: Harbor (...) with storage set to S3 (RustFS) and credentials in OpenBao; Gitea Actions (...) and a runner token would have to be created, I do not know if OpenTofu can; a pipeline file that implements semantic versioning; the code of this titanic repository should be a clone of what is on GitHub" (+ pasted `gitea_repository` migration example).
- **L2** Decisions: source repository = this repository; no DinD; buildah tested and rejected (unshare blocked by seccomp; with SYS_ADMIN the build-context overlay fails); Kaniko tested and accepted; user: "I want the runner in Kubernetes mode".
- **L3** (2026-12-05, translated) "I want us to use actions, this one for example https://code.thetadev.de/actions/kaniko". That action is `runs.using: docker` (not supported by Kubernetes-mode job pods); after a search the user chose: "use osscontainertools/kaniko-action for the build pipeline".
- **L4** T-061: spec test `req-022-harbor.sh` RED (19 FAIL), then GREEN; suite and pre-commit green. Harbor token signing needs an RSA key (RS256), the OpenBao PKI role only signed EC CSRs: role `key_type` set to `any` (cluster-init change, needs a new cluster). Chart Secrets `harbor-core`/`harbor-jobservice`/`harbor-registry` keep their names; the OpenBao-fed ones are `harbor-internal` and `harbor-registry-credentials`. Two renders with the final values are identical (no chart-generated credential); every Harbor pod meets restricted Pod Security. Open for T-064: CI push identity (robot account) and trust of the local CA by job pods and node containerd.
- **L5** T-062: spec test `req-023-gitea-actions.sh` RED (17 FAIL), then GREEN; suite and pre-commit green. Gitea reads `GITEA_RUNNER_REGISTRATION_TOKEN` at start and requires at least 32 characters (`services/actions/init.go`, release/v1.27); tofu generates 48. The official chart `helm-actions` is DinD-only, so own manifests from upstream `examples/kubernetes/kubernetes-pods.yaml`: runner `docker.gitea.com/runner:6.1.0` pinned by digest, run as UID 1000, config parsed by `gitea-runner config runner-file`. Labels `ubuntu-latest` and `kaniko` (`kubernetes://` only). Still unverified until T-065: registration with labels from the config file (not the env), job pods trusting the local CA and resolving `gitea.ai.local.test`.
