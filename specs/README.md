# Specifications

Specs are the primary source of truth. Read in this order:

1. [requirements.md](requirements.md) — EARS requirements (REQ-XXX)
2. [design.md](design.md) — architecture and technical approach
3. [tasks.md](tasks.md) — sequenced implementation tasks
4. [mvp-summary.md](mvp-summary.md) — MVP vs Advanced scope

Supporting specs: [testing-requirements.md](testing-requirements.md), [performance-benchmarks.md](performance-benchmarks.md), [user-testing-strategy.md](user-testing-strategy.md), [system-monitoring.md](system-monitoring.md), [hooks.md](hooks.md), [agents.md](agents.md), [context.md](context.md), [github-actions-requirements.md](github-actions-requirements.md).

## Workflow
1. Add/modify a requirement in requirements.md (EARS, with brackets).
2. Update design.md if the architecture changes.
3. Add tasks to tasks.md referencing the REQ ID.
4. Write a test in `tests/specs/` named after the REQ ID.
