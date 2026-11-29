#!/usr/bin/env bash
# Mixed-stack project automation. Detects Python, Node and Go components by manifest.
# Usage: ./scripts/run.sh [command] [args...]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT"

VENV_DIR=".venv"

log() { printf '\033[0;34m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$1"; }
success() { printf '\033[0;32m✅ %s\033[0m\n' "$1"; }
warn() { printf '\033[1;33m⚠️ %s\033[0m\n' "$1"; }
error() { printf '\033[0;31m❌ %s\033[0m\n' "$1" >&2; exit 1; }

has_python() { [[ -f pyproject.toml || -f requirements.txt ]]; }
has_node() { [[ -f package.json ]]; }
has_go() { [[ -f go.mod ]]; }

node_pm() {
  if [[ -f pnpm-lock.yaml ]]; then echo pnpm
  elif [[ -f yarn.lock ]]; then echo yarn
  else echo npm; fi
}

py_activate() {
  command -v python3 >/dev/null || error "python3 not found"
  [[ -d "$VENV_DIR" ]] || python3 -m venv "$VENV_DIR"
  # shellcheck disable=SC1091
  source "$VENV_DIR/bin/activate"
}

setup() {
  local found=0
  if has_python; then
    found=1; log "Python: installing dependencies"
    py_activate
    pip install -q --upgrade pip
    [[ -f requirements.txt ]] && pip install -q -r requirements.txt
    [[ -f requirements-dev.txt ]] && pip install -q -r requirements-dev.txt
    [[ -f pyproject.toml ]] && pip install -q -e ".[dev]"
  fi
  if has_node; then found=1; log "Node: installing dependencies"; "$(node_pm)" install; fi
  if has_go; then found=1; log "Go: downloading modules"; go mod download; fi
  (( found )) || warn "No stack manifest found (pyproject.toml, package.json, go.mod)"
  success "Setup done"
}

test_all() {
  local ran=0
  if has_python; then
    ran=1; py_activate; log "Python tests"
    if python -c 'import pytest_cov' 2>/dev/null; then
      pytest tests/ --cov=src --cov-report=term
    else
      pytest tests/
    fi
  fi
  if has_node; then ran=1; log "Node tests"; "$(node_pm)" test; fi
  if has_go; then ran=1; log "Go tests"; go test ./...; fi
  local t
  for t in tests/specs/*.sh; do
    [[ -e "$t" ]] || continue
    ran=1; log "Spec test: $t"; "$t"
  done
  (( ran )) || warn "No stack detected: no tests to run"
  success "Tests completed"
}

quality() {
  if has_python; then
    py_activate
    command -v ruff >/dev/null && { ruff check src tests; ruff format --check src tests; }
    command -v mypy >/dev/null && mypy src
  fi
  if has_node; then "$(node_pm)" run lint --if-present; fi
  if has_go; then test -z "$(gofmt -l .)" || error "gofmt: unformatted files"; go vet ./...; fi
  command -v shellcheck >/dev/null && shellcheck scripts/*.sh
  success "Quality checks passed"
}

security() {
  if has_python; then
    py_activate
    command -v bandit >/dev/null && bandit -q -r src
    command -v pip-audit >/dev/null && pip-audit
  fi
  if has_node; then "$(node_pm)" audit; fi
  if has_go && command -v govulncheck >/dev/null; then govulncheck ./...; fi
  success "Security checks completed"
}

build() {
  if has_python && [[ -f pyproject.toml ]]; then py_activate; python -m build; fi
  if has_node; then "$(node_pm)" run build --if-present; fi
  if has_go; then go build ./...; fi
  success "Build completed"
}

act_run() {
  command -v act >/dev/null || error "act not installed (https://github.com/nektos/act)"
  act "${1:-push}" --artifact-server-path /tmp/artifacts
  success "GitHub Actions simulation completed"
}

clean() {
  rm -rf build dist ./*.egg-info .pytest_cache .mypy_cache .ruff_cache .coverage htmlcov coverage
  find . -type d -name __pycache__ -not -path "./$VENV_DIR/*" -prune -exec rm -rf {} +
  success "Cleanup completed"
}

show_help() {
  cat <<'EOF'
Usage: ./scripts/run.sh <command>

  setup        Install dependencies for detected stacks
  test         Run all tests
  quality      Lint, format check, type check
  security     Dependency and code security scans
  build        Build artifacts
  deploy       quality + test + security + build (deployment not implemented)
  act [event]  Run GitHub Actions locally (default: push)
  clean        Remove generated files
  help         Show this help
EOF
}

case "${1:-help}" in
  setup) setup ;;
  test) test_all ;;
  quality) quality ;;
  security) security ;;
  build) build ;;
  deploy) quality; test_all; security; build; warn "Deployment step not implemented" ;;
  act) act_run "${2:-push}" ;;
  clean) clean ;;
  help|-h|--help) show_help ;;
  *) show_help; exit 1 ;;
esac
