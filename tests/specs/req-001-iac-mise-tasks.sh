#!/usr/bin/env bash
# REQ-001 / T-004 — Spec: specs/requirements.md#REQ-001
# The OpenTofu operations are exposed as mise tasks that run in iac/ and pass extra arguments through.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }

tasks="$(mise tasks ls 2>/dev/null)"
for t in init fmt validate test plan apply destroy output; do
  if grep -qE "^tofu:$t\b" <<<"$tasks"; then ok "task tofu:$t exists"; else no "task tofu:$t missing"; fi
done

# Run from another directory: tasks must still operate on iac/.
cd /tmp
if mise -C "$OLDPWD" run -q tofu:init >/dev/null; then ok "tofu:init runs"; else no "tofu:init failed"; fi
if mise -C "$OLDPWD" run -q tofu:validate >/dev/null; then ok "tofu:validate runs"; else no "tofu:validate failed"; fi
# Extra args reach tofu: -json on an empty state prints {}.
out="$(mise -C "$OLDPWD" run -q tofu:output -- -state=/nonexistent.tfstate -json 2>/dev/null || true)"
if [[ "$(tr -d '[:space:]' <<<"$out")" == "{}" ]]; then ok "arguments are passed through"; else no "arguments not passed through: $out"; fi
exit $fail
