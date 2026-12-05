# Project: ai-dev-local-infra-starter
# Stack: mixed
# Generated: 2026-11-29
# Development Methodology: Specification-Driven Development (SDD)

This is the single source of truth for all development standards, conventions, rules, and specifications for this project. Claude Code and other AI assistants should read this file first and follow these guidelines for all operations.

## 📚 Specification-Driven Development

This project follows Specification-Driven Development (SDD). All features MUST have specifications before implementation.

### Specification Framework
```
specs/
├── README.md                       # Specification guide and navigation
├── requirements.md                 # EARS-formatted requirements
├── design.md                       # Technical architecture and design
├── tasks.md                        # Atomic, sequenced implementation tasks (Feature column links features/)
├── features/                       # One document per feature: quoted requests, tasks, decision and evidence log
├── mvp-summary.md                  # MVP vs Advanced feature separation
├── testing-requirements.md         # Test coverage requirements
├── performance-benchmarks.md       # Performance targets and metrics
├── user-testing-strategy.md        # User validation approach
├── system-monitoring.md            # Operational monitoring strategy
├── hooks.md                        # Development lifecycle automation
├── agents.md                       # Multi-agent orchestration
├── context.md                      # Data classification and context management
└── github-actions-requirements.md  # CI/CD automation specs
```

### EARS Requirements Pattern
All requirements follow EARS syntax with brackets:

- **Event-Driven**: "When [trigger], the system shall [response]"
- **State-Driven**: "While [precondition], the system shall [response]"
- **Ubiquitous**: "The system shall [response]"
- **Optional Feature**: "Where [feature], the system shall [response]"
- **Unwanted Behavior**: "If [trigger], then the system shall [response]"

### Specification Coverage Requirements
- Every feature must have corresponding specifications
- Every specification must have corresponding tests
- Minimum spec coverage: 95% of all features
- Spec-to-test mapping: automated validation required
- EARS compliance: 100% mandatory for all requirements

### EARS Validation Examples
✅ "When [user clicks save], the system shall [persist data to database]"
✅ "While [backup is running], the system shall [display progress indicator]"
✅ "The system shall [authenticate users before access]"
✅ "Where [admin privileges], the system shall [allow user management]"
✅ "If [network timeout occurs], then the system shall [retry 3 times]"

❌ "User can save data" (not EARS format)
❌ "System should authenticate" (missing brackets)
❌ "When user saves, validate" (incomplete structure)

## 🎯 Project Goals & Context
- Primary objective: [Define main goal and success metrics]
- Technical requirements: [Core technical needs and constraints]
- Business objectives: [Business value delivered]
- User value: [What users gain from this system]

## 📋 Requirements Management

```yaml
requirement_structure:
  id: "REQ-XXX"
  pattern: "Event-Driven|State-Driven|Ubiquitous|Optional|Unwanted"
  requirement: "MUST follow exact EARS syntax with brackets"
  rationale: "Why this requirement exists"
  acceptance_criteria: "Testable criteria for validation"
  priority: "MVP|ADVANCED"
```

### MVP vs Advanced Features
- ✅ Include in MVP if: essential for core workflow
- ⚠️ Move to Advanced if: complex edge cases or optimizations

## 📁 Directory Structure
```
project/
├── iac/                 # OpenTofu (libvirt VM, Talos, Cilium, Flux)
├── kubernetes/          # Flux layers (GitOps manifests)
├── images/              # Container images and their code
├── tests/               # specs/ (spec compliance)
├── specs/               # SPECIFICATIONS (CRITICAL)
├── docs/                # api/, architecture/, guides/
├── .claude/             # commands/, hooks/, knowledge/
├── scripts/             # run.sh automation entry point
├── .github/workflows/   # CI/CD configuration
└── AI_INTERACTIONS.md   # AI development log
```

## 🏷️ Naming Conventions

### Files and Directories
- Files: kebab-case (e.g., user-service.js); Python modules: snake_case
- Test files: `*.test.*`, `*.spec.*`, `test_*.py`, `*_test.go`
- Config files: dot-prefixed (e.g., .env, .eslintrc)
- Documentation: UPPER-CASE.md for root docs, kebab-case.md elsewhere

### Code Conventions
- Classes/Types: PascalCase
- Functions/Methods: camelCase (JS/TS), snake_case (Python), MixedCaps (Go)
- Constants: UPPER_SNAKE_CASE
- Database: snake_case for tables and columns

## 💻 Language/Framework Standards - mixed

Each component lives in its own directory with its own toolchain manifest. `scripts/run.sh` detects stacks by manifest.

- **Python** (`pyproject.toml`): Python 3.11+, type hints, ruff (lint+format), mypy, pytest + pytest-cov.
- **Node/TypeScript** (`package.json`): Node 20+, TypeScript strict, ESLint + Prettier, tests via the package `test` script.
- **Go** (`go.mod`): `gofmt`, `go vet`, table-driven tests with `go test ./...`.
- **Shell**: `set -euo pipefail`, shellcheck-clean.
- **Infra (IaC/containers)**: pinned versions, no secrets in files, lint with the tool's native validator.

## 🧪 Testing Strategy

Every specification has corresponding tests that reference it:

```python
def test_req_001_example():
    """REQ-001 — Spec: specs/requirements.md#REQ-001"""
```

- Unit tests: minimum 80% code coverage
- Specification tests: 100% requirement coverage
- Integration tests: all API endpoints and database operations
- E2E tests: critical user journeys
- Performance tests: meet targets from specs/performance-benchmarks.md

## 🔐 Security Standards
- Input validation on all user inputs; parameterized queries
- HTTPS only; rate limiting; authentication for non-public endpoints
- Short-lived tokens; correct CORS; security headers (CSP, HSTS, X-Frame-Options)
- Encryption at rest and in transit (TLS 1.2+)
- No secrets in code (environment variables / secret manager)
- Regular dependency vulnerability scanning; audit logging for sensitive operations

## 🚀 CI/CD Pipeline
1. Specification validation
2. Build
3. Test (including spec compliance)
4. Quality gates (incl. spec coverage)
5. Documentation validation
6. Deployment
7. Post-deployment verification

## 🔄 Git & Version Control
- Trunk-based development with short-lived branches: `feature/REQ-XXX-description`
- Main is always deployable
- Conventional Commits referencing specs: `feat(REQ-001): implement requirement`
- Atomic commits (one logical change)

## 🛠️ Development Workflow

1. **Specification** (always first): update specs/requirements.md (EARS), specs/design.md, specs/tasks.md.
2. **Implementation**: reference the REQ in code/tests, follow design and task order.
3. **Validation** (gate): run `./scripts/run.sh test`; all tests must pass before the next spec.

### Test Gate
- Run `./scripts/run.sh test` before and after changes.
- If any test fails: stop, fix, re-run until green, then continue.
- Log significant results in AI_INTERACTIONS.md.

### Code Review Checklist
- [ ] References correct specification (REQ-XXX)
- [ ] Requirements are EARS-compliant
- [ ] Specification tests added/updated and passing
- [ ] Implementation matches specs/design.md
- [ ] Performance meets specs/performance-benchmarks.md
- [ ] specs/ updated; no unspecified functionality added

## 📝 Documentation Standards
- README.md: project overview
- CLAUDE.md: this file
- specs/: all specifications (primary source)
- AI_INTERACTIONS.md: brief log of significant AI-assisted work

Log entry format:
```
## YYYY-MM-DD HH:MM - <title>
**H:** <request>
**AI:** <what was done>
**Result:** ✅ | ❌ | ⚠️
**Spec Updated:** <REQ / none>
**Commit:** <sha>
```

## 🤖 AI-Assisted Development
- Read specs/ before any work; reference REQ IDs in prompts.
- Validate all generated code against specs.
- Do not start a new spec while tests are failing or requirements are not EARS-compliant.

Prompt template: "Implementing [REQ-XXX] from specs/requirements.md ([MVP/ADVANCED], [EARS pattern]). Follow specs/design.md. Run ./scripts/run.sh test and confirm all pass."

## ✅ Definition of Done
- [ ] Requirements implemented and EARS-compliant
- [ ] Design follows specs/design.md; performance targets met
- [ ] Spec tests 100% requirement coverage; unit coverage ≥80%; all tests pass
- [ ] Docs and specs updated; code reviewed
- [ ] CI green; security scan passing; monitoring per specs/system-monitoring.md

## 🔄 Continuous Improvement
When implementation teaches something new: log it in AI_INTERACTIONS.md, update the spec with a date marker, add a test, commit with the spec reference.

---

Last Updated: 2026-11-29
Version: 1.0.0
Methodology: Specification-Driven Development (SDD)

⚠️ All features MUST have specifications in specs/ BEFORE implementation.
