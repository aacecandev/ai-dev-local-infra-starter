# First serving image without manual steps (REQ-030)

Branch `feature/REQ-030-serving-image-bootstrap`; delivery `ask-on-risk`; runner `./scripts/run.sh test` (spec tests) and `python3 -I kubernetes/apps/serving/bootstrap/test_bootstrap_image.py`.

## Specs

- **S1** (translated) "this whole process has to be automatic, so the ResourceSetInputProvider serving-image must depend on harbor and gitea-actions, and declare an initContainer that triggers the image build". A ResourceSetInputProvider has neither `dependsOn` nor a pod (Flux Operator API), so the agreed design (L2) puts the dependencies on the Kustomization `serving` and the build trigger in a Job.
- **S2** Job `serving-image-bootstrap`: no image in Harbor → dispatch the Gitea release workflow and wait for the tag; image present → nothing.
- **S3** Assumption: dispatching needs its own Gitea user with write on `mlops/titanic` only, not the jupyter token.
- **S4** Assumption: a dispatch with no release due rebuilds the highest existing tag, so a failed first build can be retried.

## Tasks

| ID | Specs | Task | Route | Status | Commit |
|----|-------|------|-------|--------|--------|
| T-081 | S2, S4 | `release.yaml` `workflow_dispatch` and rebuild | inline | done | |
| T-082 | S3 | `release-bot` user, collaborator, token | inline | done | |
| T-083 | S1, S2 | Job, script, unit tests, `serving` dependencies and timeout, docs | inline | done | |
| T-084 | S1 | Live check on a new cluster | — | done | see L5 |

## Log

- **L1** (translated) "the point is that this whole process has to be automatic, so the ResourceSetInputProvider serving-image must depend on harbor and gitea-actions, and declare an initContainer that triggers the image build".
- **L2** Proposed and accepted ("yes"): dependencies on the per-app Kustomization `serving` (REQ-029), a Job instead of an initContainer, the provider unchanged. Found that PR #52 (REQ-029) had been merged into #51's branch, not `main`; re-landed as #64 first.
- **L3** Evidence: Gitea 1.27.0 swagger has `POST /repos/{owner}/{repo}/actions/workflows/{workflow_id}/dispatches` (`ref`, `inputs`) and `GET /repos/{owner}/{repo}/actions/runs` (`workflow_runs[].status`, `path`). Harbor answers `GET /v2/mlops/serving/tags/list` with the `harbor-pull` robot's Basic auth (`{"tags":["1.0.0"]}` on the current cluster).
- **L4** RED: `tests/specs/req-030-serving-image-bootstrap.sh` 27 FAIL before the change; GREEN after. Unit tests: 8 OK. The live proof needs a new cluster: on the current one `mlops/serving:1.0.0` already exists, so the Job ends at once.
- **L5** 2026-12-05, T-084 live on a new cluster (`mise run up`, main at `f72ea09`; the `titanic-code` deadlock fixed later in `7fd6a0c` did not involve `serving`): `kubectl -n serving logs job/serving-image-bootstrap` shows `dispatched release.yaml on main (1/3)`, four `release run queued or running` polls, then `mlops/serving has a release tag in Harbor: nothing to do`; the Job started 17:00:39Z and completed 17:02:25Z (`succeeded=1`). The Kustomization `serving` became Ready and the Deployment runs `harbor.ai.local.test/mlops/serving:1.0.0@sha256:b03d41ad11ae005941e3ce1d5e4a6a285297a4f7dbaf1e35f4ab91b8c3d6bfaa`, with no manual step.
