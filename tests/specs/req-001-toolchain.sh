#!/usr/bin/env bash
# REQ-001 / T-001 — Spec: specs/requirements.md#REQ-001
# Verifies every tool pinned in mise.toml resolves to its pinned version.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
check() { # name expected actual
  if [[ "$3" == *"$2"* ]]; then echo "ok   $1 $2"; else echo "FAIL $1: expected $2, got: $3"; fail=1; fi
}
v() { grep -E "^$1 *=" mise.toml | cut -d'"' -f2; }
run() { mise exec -- "$@" 2>/dev/null | head -1; }

check opentofu "$(v opentofu)" "$(run tofu version)"
check talosctl "$(v talosctl)" "$(mise exec -- talosctl version --client --short 2>/dev/null | grep -m1 Talos)"
check kubectl  "$(v kubectl)"  "$(run kubectl version --client)"
check flux2    "$(v flux2)"    "$(run flux --version)"
check sops     "$(v sops)"     "$(run sops --version)"
check age      "$(v age)"      "$(run age --version)"
check helm     "$(v helm)"     "$(run helm version --short)"
check gitleaks "$(v gitleaks)" "$(run gitleaks version)"
check pre-commit "$(v pre-commit)" "$(run pre-commit --version)"
exit $fail
