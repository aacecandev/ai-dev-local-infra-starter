#!/usr/bin/env bash
# REQ-030 / T-081..T-083 — Spec: specs/requirements.md#REQ-030
# On a new cluster the first serving image is built without manual steps: a Job starts the Gitea
# release workflow when Harbor has no image yet.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

# --- criterion 1: serving waits for Harbor and the runner, with room for a build --------------
rset="$(mise exec -- flux-operator build rset -f kubernetes/flux/cluster/apps.yaml 2>&1)"
ks="$(awk 'BEGIN{RS="---"} index($0, "\nkind: Kustomization\n") && index($0, "\n  name: serving\n")' <<<"$rset")"
has "$ks" "^  - name: gitea-actions$" "serving dependsOn gitea-actions"
has "$ks" "^  - name: harbor$" "serving dependsOn harbor"
has "$ks" "^  timeout: 30m$" "serving health check waits up to 30m (one image build)"
others="$(awk 'BEGIN{RS="---"} index($0, "\nkind: Kustomization\n") && !index($0, "\n  name: serving\n")' <<<"$rset")"
hasnt "$others" "^  timeout: 30m$" "the other applications keep the 10m timeout"

# --- criterion 2: the release workflow can be dispatched and rebuilds the current release -----
wf="$(cat .gitea/workflows/release.yaml)"
has "$wf" "^  workflow_dispatch:" "release workflow accepts workflow_dispatch"
has "$wf" "^  push:" "release workflow still runs on push"
ver="$(awk '/- name: Next version/{f=1} f' .gitea/workflows/release.yaml | sed '/- name: Tag and release/q')"
has "$ver" 'workflow_dispatch' "Next version handles a dispatch"
has "$ver" "tag --merged HEAD --list 'v\[0-9\]\*" "a dispatch with no release due rebuilds the highest existing tag"
has "$(awk '/- name: Tag and release/{f=1} f' .gitea/workflows/release.yaml | sed -n 1,3p)" \
  "steps.next.outputs.rebuild != 'true'" "a rebuild creates no tag and no release"

# --- criterion 3: a Gitea user that can only dispatch on mlops/titanic ------------------------
users="$(cat kubernetes/apps/gitea/tofu-users/main.tf)"
has "$users" 'resource "gitea_user" "release_bot"' "Gitea user release-bot"
has "$users" 'name *= "platform/gitea/release-bot-user"' "release-bot password in OpenBao"
repos="$(cat kubernetes/apps/gitea/tofu-repos/main.tf)"
has "$(awk '/resource "gitea_repository_collaborator" "release_bot"/,/^}/' <<<"$repos")" 'permission *= "write"' \
  "release-bot writes to mlops/titanic (needed to dispatch)"
tok="$(cat kubernetes/apps/gitea/tofu-token/main.tf)"
has "$(awk '/resource "gitea_token" "release_bot"/,/^}/' <<<"$tok")" 'scopes *= \["write:repository"\]' \
  "release-bot token scoped to write:repository only"
has "$tok" 'name *= "platform/gitea/release-bot"' "release-bot token in OpenBao"

# --- criterion 4: the bootstrap Job ----------------------------------------------------------
out="$(mise exec -- kubectl kustomize kubernetes/apps/serving)"
job="$(doc Job serving-image-bootstrap)"
if [[ -n "$job" ]]; then ok "Job serving-image-bootstrap"; else no "Job serving-image-bootstrap"; fi
has "$job" "kustomize.toolkit.fluxcd.io/force: Enabled" "Flux recreates the Job when it changes"
hasnt "$job" "ttlSecondsAfterFinished" "the finished Job stays (Flux would recreate it)"
has "$job" "activeDeadlineSeconds: [0-9]+" "the Job has a deadline"
has "$job" "automountServiceAccountToken: false" "no ServiceAccount token"
has "$job" "runAsNonRoot: true" "runs as non-root"
has "$job" "allowPrivilegeEscalation: false" "no privilege escalation"
has "$job" "readOnlyRootFilesystem: true" "read-only root filesystem"
has "$job" "image: python:[0-9.]+-slim@sha256:[0-9a-f]{64}" "image pinned by digest"
has "$job" "secretName: harbor-pull" "Harbor tag lookup with the existing pull robot"
has "$job" "secretName: serving-ca" "TLS verified against the local CA"
has "$job" "name: gitea-release-bot" "Gitea token from the release-bot secret"
es="$(doc ExternalSecret gitea-release-bot)"
has "$es" "key: platform/gitea/release-bot" "ExternalSecret reads platform/gitea/release-bot"

script=kubernetes/apps/serving/bootstrap/bootstrap_image.py
if [[ -f $script ]]; then
  if python3 -I -m py_compile "$script" 2>/dev/null; then ok "bootstrap script compiles"; else no "bootstrap script compiles"; fi
  s="$(cat "$script")"
  has "$s" '/v2/\{repository\}/tags/list' "checks the tags RSIP serving-image reads"
  has "$s" '"IMAGE_REPOSITORY", "mlops/serving"' "default repository mlops/serving"
  has "$s" '/actions/workflows/\{workflow\}/dispatches' "dispatches the workflow"
  has "$s" '"WORKFLOW", "release.yaml"' "default workflow release.yaml"
  has "$s" "/actions/runs" "does not dispatch again while a run is queued or running"
  hasnt "$s" "CERT_NONE|_create_unverified_context|verify=False" "never disables TLS verification"
else
  no "bootstrap script $script"
fi
if python3 -I kubernetes/apps/serving/bootstrap/test_bootstrap_image.py >/dev/null 2>&1; then
  ok "bootstrap script unit tests"
else
  no "bootstrap script unit tests (python3 -I kubernetes/apps/serving/bootstrap/test_bootstrap_image.py)"
fi

# --- criterion 5: docs -----------------------------------------------------------------------
has "$(cat docs/guides/serving.md)" "^## First image on a new cluster" "serving guide explains the first image"
# shellcheck disable=SC2016 # backticks are literal Markdown
has "$(cat docs/architecture/flux-layers.md)" '\| `serving` \|.*`gitea-actions`' "flux-layers table lists serving on gitea-actions"
exit $fail
