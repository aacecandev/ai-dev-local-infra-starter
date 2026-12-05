# AGENTS.md

Instructions for AI coding agents working in this repository. `CLAUDE.md` holds the full
development standards.

## Every commit

- Review the "Credentials per URL" table in [docs/guides/openbao.md](docs/guides/openbao.md).
  If the commit adds, removes or renames an `HTTPRoute` hostname, or changes an OpenBao path
  under `secret/platform/`, update the table in the same commit.
- Whenever an `HTTPRoute` is created for a frontend (a UI or an API people open), update
  Homepage in the same commit: add its button, with an `https://<hostname>` link and a short
  description, to the right group of `kubernetes/apps/homepage/config/services.yaml` (REQ-018).
  Renaming or removing the route updates or removes the button. `tests/specs/req-018-homepage.sh`
  fails until the buttons and the routes match.

## Feature documents

Feature documents (requests quoted in English, tasks, log of decisions and evidence) live in
`specs/features/<feature>.md`, next to the requirements they implement; there is no `odd/`
directory. Every task row in `specs/tasks.md` links its feature document in the Feature column.

