#!/usr/bin/env bash
# REQ-020 / T-056 — Spec: specs/requirements.md#REQ-020
# Self-hosted Renovate in GitHub Actions, authenticated as a GitHub App.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }

wf="$(cat .github/workflows/renovate.yaml)"
has "$wf" "cron: " "runs on a schedule"
has "$wf" "workflow_dispatch:" "runs on demand"
has "$wf" "^permissions:" "workflow sets its permissions"
has "$(sed -n '/^permissions:/,/^[a-z]/p' <<<"$wf")" "contents: read" "GITHUB_TOKEN is read-only (the App token does the writes)"
has "$wf" "actions/create-github-app-token@[0-9a-f]{40} # v" "App token action pinned by SHA"
has "$wf" "renovatebot/github-action@[0-9a-f]{40} # v" "Renovate action pinned by SHA"
has "$wf" "renovate-version: [0-9]+\.[0-9]+\.[0-9]+$" "Renovate version pinned"
has "$wf" 'client-id: \$\{\{ vars.RENOVATE_APP_CLIENT_ID \}\}' "App Client ID from a repository variable"
has "$wf" 'private-key: \$\{\{ secrets.RENOVATE_APP_PRIVATE_KEY \}\}' "App private key from a secret"
hasnt "$wf" "RENOVATE_TOKEN|secrets.GITHUB_TOKEN|PAT" "no long-lived token"

cfg="$(cat .github/renovate.json5)"
for p in semantic labels groups customManagers; do
  if [[ -f ".renovate/$p.json5" ]]; then
    has "$cfg" "local>aacecandev/ai-dev-local-infra-starter//.renovate/$p.json5" "preset $p extended"
  else no "preset .renovate/$p.json5 exists"; fi
done
has "$cfg" "automerge: false" "nothing merges automatically"
has "$cfg" 'ignorePaths: \["kubernetes/apps/prefect/flows/\*\*"\]' "hash-locked flow requirements left to the manual uv export"

# Every `# renovate:` comment sits right above a value the custom managers can read.
while IFS=: read -r file line _; do
  next="$(sed -n "$((line + 1))p" "$file")"
  has "$next" '(= *"[^"]+"|prefectTag: \S+|digest: sha256:[0-9a-f]+)' "$file:$line marks a readable version"
done < <(grep -rn "# renovate:" iac kubernetes --include='*.tf' --include='*.yaml')
has "$(cat .renovate/customManagers.json5)" 'runtime-default-image-ack' "custom manager keeps the RustFS image ack annotation in step with the image"
has "$(cat .pre-commit-config.yaml)" '\.renovate/\.\+\\\.json5' "pre-commit validates the presets"
exit $fail
