# ai-dev-local-infra-starter

Developed with **Specification-Driven Development (SDD)**. Specs in [`specs/`](specs/README.md) come before code; standards live in [`CLAUDE.md`](CLAUDE.md).

## Quick start
Prerequisite: mise and the project tools, installed per user (no sudo). See [docs/guides/getting-started.md](docs/guides/getting-started.md).

```bash
mise trust && mise install
mise run secrets:init    # project age key + local CA, see docs/guides/secrets.md
./scripts/run.sh setup   # install dependencies for detected stacks
./scripts/run.sh test    # run all tests
./scripts/run.sh help    # list commands
```

## Workflow
1. Write an EARS requirement in `specs/requirements.md`
2. Update `specs/design.md` and `specs/tasks.md`
3. Add a spec test in `tests/specs/`
4. Implement in `src/`, run `./scripts/run.sh test` until green

## Layout
`src/` code · `tests/` unit/integration/e2e/specs · `specs/` specifications · `docs/` documentation · `scripts/` automation · `config/` · `ci/`
