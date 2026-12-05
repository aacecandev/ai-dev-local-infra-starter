# Specifications

Specs are the primary source of truth. Read in this order:

1. [requirements.md](requirements.md) — EARS requirements (REQ-XXX)
2. [design.md](design.md) — architecture and technical approach
3. [tasks.md](tasks.md) — sequenced implementation tasks; the Feature column links each task to its feature document
4. [mvp-summary.md](mvp-summary.md) — MVP vs Advanced scope
5. [features/](features/) — one document per feature: the user's requests quoted (`S#`), its tasks, and a log of decisions, evidence and live checks (`L#`)

Supporting specs: [testing-requirements.md](testing-requirements.md), [performance-benchmarks.md](performance-benchmarks.md), [user-testing-strategy.md](user-testing-strategy.md), [system-monitoring.md](system-monitoring.md), [hooks.md](hooks.md), [agents.md](agents.md), [context.md](context.md), [github-actions-requirements.md](github-actions-requirements.md).

## Workflow
1. Add/modify a requirement in requirements.md (EARS, with brackets).
2. Update design.md if the architecture changes.
3. Add tasks to tasks.md referencing the REQ ID; for work that spans several tasks or sessions, keep its feature document in `features/<feature>.md` and link it from the Feature column.
4. Write a test in `tests/specs/` named after the REQ ID.
