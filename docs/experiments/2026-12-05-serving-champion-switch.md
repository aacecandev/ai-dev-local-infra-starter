# Experiment: serving the Titanic champion and switching it live (2026-12-05)

This report describes the first end-to-end run of the inference API (REQ-025) on a freshly built
cluster: how a commit became a running API without any commit to Git for the deployment, and how
long the API took to serve a new champion after its alias moved in MLflow.

| | |
| --- | --- |
| Cluster | New cluster from branch `feature/REQ-025-serving` (commit `e76cadd`) |
| Image | `harbor.ai.local.test/mlops/serving:0.1.0@sha256:04ad214f...`, built by the release pipeline (REQ-024) |
| Model | `titanic-survival`: v1 (first training after the data load) and v2 (manual retraining, same data) |
| Result | Deployed by digest with no commit; champion switches served in **15 s** (v1 → v2) and **43.9 s** (v2 → v1), same pod, 0 restarts |

## From commit to running API

```mermaid
flowchart LR
    push["git push HEAD:main<br/>Gitea mlops/titanic"] --> version["job version<br/>0.1.0, tag, release"]
    version --> build["job build (kaniko pod)<br/>images/serving"]
    build --> harbor[("Harbor<br/>mlops/serving:0.1.0")]
    harbor --> rsip["ResourceSetInputProvider<br/>tag 0.1.0 + digest"]
    rsip --> rs["ResourceSet<br/>Deployment tag@digest"]
    rs --> pod["pod pulls from Harbor<br/>(node trusts the local CA)"]
```

| Step | Started by | Outcome |
| --- | --- | --- |
| Cluster built from the branch (`mise run down`, `mise run up -- -var flux_ref=...`) | **Manual** (operator) | Talos nodes with the local CA as a `TrustedRootsConfig`; Flux deploys every layer |
| `harbor-ci` tofu module | Automatic (Flux) | Harbor project `mlops`, robots `gitea-ci` (push) and `cluster-pull` (pull), secrets in OpenBao |
| Push of the branch to `main` of `mlops/titanic` | **Manual** (operator) | Release pipeline run |
| Job `version` | Automatic (Gitea Actions) | Version `0.1.0` (no tag yet in this new Gitea), tag and release `v0.1.0` |
| Job `build` | Automatic | Kaniko in a `kaniko` job pod cloned the commit and pushed `mlops/serving:0.1.0` |
| `ResourceSetInputProvider` `serving-image` | Automatic (every 5 min) | Exported tag `0.1.0` and digest `sha256:04ad214f...` |
| `ResourceSet` `serving` | Automatic | Deployment `serving:0.1.0@sha256:04ad214f...`; the node pulled it from Harbor with the `cluster-pull` robot |

Live answers right after the rollout:

| Request | Answer |
| --- | --- |
| `GET /model` | `{"name":"titanic-survival","alias":"champion","version":"1",...}` |
| `POST /predict`, first-class woman, 29, fare 80, Southampton | survived, probability 0.977 |
| `POST /predict`, third-class man, 30, fare 7.25, Southampton | not survived, probability 0.107 |
| `POST /predict` with `pclass: 4` | 422 |

## Switching the champion

The API reads the alias every 60 s (`RELOAD_SECONDS`) and swaps the model in place when it moves.

1. A manual `titanic-train` run registered v2. On the same data and with the same score it was not
   promoted (REQ-021 rule 3), so `@champion` stayed on v1.
2. The MLflow admin set `@champion` to v2 through the API at 06:39:00; the API served v2 at
   06:39:15 (**15 s**).
3. With the commands of the guide, the alias went back to v1; the API served it after **43.9 s**.
4. Both times: the same pod (`serving-5656f5f5b6-649k7`), 0 restarts, `/healthz` 200 throughout.

The time depends on where the 60 s cycle stands when the alias moves: anything between 0 and 60 s
plus the model download and load (a few seconds) is expected.

## Manual versus automatic

| Automatic | Manual |
| --- | --- |
| Harbor project, robots and their secrets (`harbor-ci`) | Building the cluster from the branch |
| Version, tag, release, image build and push (pipeline) | Pushing the branch to `mlops/titanic` |
| Tag discovery and the Deployment at `tag@digest` (Flux Operator) | The second training and both alias moves (to test the switch) |
| Following the champion alias (the API itself) | Reading the results |

In normal use only the push is manual: the image, its deployment and the champion it serves follow
by themselves.

## Found during the run

- Reloads are logged at INFO by the `serving` logger, which uvicorn does not configure, so they do
  not appear in `kubectl logs`; only warnings and errors do. To fix with monitoring (step 5).

## Reproduce

Commands: [docs/guides/serving.md](../guides/serving.md), sections "Test a champion change and
measure the time" and "Test a new image version"; the pipeline push:
[docs/guides/gitea-actions.md](../guides/gitea-actions.md#test-the-release-pipeline).

## Related

- Specs: REQ-021 (training flow), REQ-022 (Harbor), REQ-023 (Gitea Actions), REQ-024 (release
  pipeline), REQ-025 (inference API) in `specs/requirements.md`
- Feature logs: `specs/features/req22-25-build-platform.md`, `specs/features/req25-26-serving.md` (L7)
- Earlier report: [2026-12-05-titanic-champion.md](2026-12-05-titanic-champion.md)
