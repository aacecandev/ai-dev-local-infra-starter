# AGENTS.md

Instructions for AI coding agents working in this repository. `CLAUDE.md` holds the full
development standards.

## Every commit

- Review the "Credentials per URL" table in [docs/guides/openbao.md](docs/guides/openbao.md).
  If the commit adds, removes or renames an `HTTPRoute` hostname, or changes an OpenBao path
  under `secret/platform/`, update the table in the same commit.
- An added, removed or renamed `HTTPRoute` hostname also needs its button in
  `kubernetes/apps/homepage/config/services.yaml` (REQ-018); `tests/specs/req-018-homepage.sh`
  fails until they match.
