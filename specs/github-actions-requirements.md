# GitHub Actions Requirements

Workflows live in `.github/workflows/`. Gitea Actions inside the cluster (REQ-023, REQ-024) are specified in `specs/requirements.md`.

### REQ-CI-001: Test on pull request
- **Pattern:** Event-Driven
- **Requirement:** When [a pull request is opened or updated], the system shall [run ./scripts/run.sh test]
- **Priority:** MVP
- **Status:** Not implemented. No workflow runs on pull requests; tests run locally and in the pre-commit hooks.

### REQ-CI-002: Scheduled dependency updates
- **Pattern:** Event-Driven
- **Requirement:** When [the 6-hour schedule fires, the workflow is dispatched manually, or the Renovate configuration changes on `main`], the system shall [run self-hosted Renovate authenticated as a GitHub App installed only on this repository]
- **Rationale:** REQ-020. A 1-hour App token per run, no long-lived credential.
- **Acceptance Criteria:**
  1. `.github/workflows/renovate.yaml` with `permissions: contents: read` and a single concurrency group.
  2. Manual dispatch accepts `dryRun` and `logLevel`.
- **Priority:** ADVANCED
- **Status:** Implemented (`.github/workflows/renovate.yaml`, guide `docs/guides/renovate.md`).
