# User guides for deploying and operating the environment (REQ-032)

Branch `docs/REQ-032-user-guides`; delivery `ask-on-risk`; runner: structural checks (links resolve, cited paths exist), `./scripts/run.sh test`.

## Specs

- **S1** (translated) "we need extra guides: how to create buckets, with their secrets; how to create repositories in Gitea, with their secrets; how to create secrets; how to create gitea workflows; how to add notebooks to jupyter; how to add prefect flows".
- **S2** Extra guides proposed and accepted ("all"): add a new service or application with Flux; create a PostgreSQL database with CloudNativePG; publish images to Harbor; Grafana/Prometheus dashboards and alerts; troubleshoot Flux.
- **S3** (translated) "two separate guide sections should be created: one for deployment and one for operation".
- **S4** README rewrite requested earlier in this session (intro: lab environment for end-to-end ML, automated, DevOps/MLOps; table of contents; Titanic use case as an example only, technologies; hardware and software; links to architecture diagrams and runbooks; repository structure; fork first; GPU decision first; ~15 min deploy).
- **S5** Assumption: guides are in English, use the mechanisms already in the repository, and cite real paths.

## Tasks

| ID | Specs | Task | Route | Status | Commit |
|----|-------|------|-------|--------|--------|
| T-087 | S1, S2, S5 | `create-bucket.md`, `create-secret.md`, `create-database.md` | delegated (parallel) | done | |
| T-088 | S1, S2, S5 | `create-gitea-repository.md`, `create-gitea-workflow.md`, `publish-images-harbor.md` | delegated (parallel) | done | |
| T-089 | S1, S5 | `add-jupyter-notebook.md`, `add-prefect-flow.md` | delegated (parallel) | done | |
| T-090 | S2, S5 | `add-service.md`, `add-dashboards-alerts.md`, `troubleshoot-flux.md` | delegated (parallel) | done | |
| T-091 | S3, S4 | README sections, link check | inline | done | |

Route evidence: four independent documentation units with disjoint files, each needing its own exploration of the repository (Writer trigger, parallelism).

## Log

- **L1** (translated) "we need extra guides: how to create buckets, with their secrets / how to create repositories in gitea, with their secrets / how to create secrets / how to create gitea workflows / how to add notebooks to jupyter / how to add prefect flows. Think whether I am missing any guide a user of the environment may need. Also, I think two separate sections of guides should be created: one for deployment and another for operation."
- **L2** (translated) "all, open a specs/features" — accepting the five extra guides of S2.
- **L3** T-087..T-090 written by four parallel writers; T-091 README inline. Structural check: every relative link in README and the 11 new guides resolves; every cited repository path exists except `.gitea/workflows/ci.yaml` and `.gitea/workflows/image.yaml`, which are files the guides tell the user to create. Not run against a cluster: commands, CNPG service names, bucket creation by the RustFS operator, and the `flux-system` Kustomization name are unverified (writers' reports).
