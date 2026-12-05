#!/usr/bin/env bash
# REQ-024 / T-064 — Spec: specs/requirements.md#REQ-024
# Release pipeline: semantic version from Conventional Commits, tag, release, Kaniko builds.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
root="$PWD"

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
eq() { if [ "$1" = "$2" ]; then ok "$3"; else no "$3 (got '$1', want '$2')"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

# --- criterion 1: next version from the commits ---------------------------------------------
scratch="$(mktemp -d)"; trap 'rm -rf "$scratch"' EXIT
repo() { # new repository with the given commit messages; a message "tag:vX" tags HEAD
  local d="$scratch/r$RANDOM$RANDOM"; git init -q "$d"
  for m in "$@"; do
    case "$m" in
      tag:*) git -C "$d" tag "${m#tag:}" ;;
      *) git -C "$d" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$m" ;;
    esac
  done
  echo "$d"
}
next() { (cd "$1" && "$root/scripts/next-version.sh"); }
eq "$(next "$(repo 'feat: a')")" "0.1.0" "no tag: starts from 0.0.0 (feat -> 0.1.0)"
eq "$(next "$(repo 'feat: a' 'tag:v1.2.3' 'fix: b')")" "1.2.4" "fix bumps patch"
eq "$(next "$(repo 'feat: a' 'tag:v1.2.3' 'perf(x): b')")" "1.2.4" "perf bumps patch"
eq "$(next "$(repo 'feat: a' 'tag:v1.2.3' 'fix: b' 'feat(api): c')")" "1.3.0" "feat bumps minor"
eq "$(next "$(repo 'feat: a' 'tag:v1.2.3' 'feat!: c')")" "2.0.0" "'!:' bumps major"
eq "$(next "$(repo 'feat: a' 'tag:v1.2.3' $'fix: c\n\nBREAKING CHANGE: gone')")" "2.0.0" "BREAKING CHANGE footer bumps major"
eq "$(next "$(repo 'feat: a' 'tag:v1.2.3' 'docs: b' 'chore(deps): c')")" "" "no releasable commit prints nothing"
eq "$(next "$(repo 'feat: a' 'tag:v1.2.3' 'tag:v1.4.0' 'fix: b')")" "1.4.1" "starts from the highest tag"
eq "$(next "$(repo 'feat: a' 'tag:v1.2.3' 'Merge feat into main' 'fixup typo')")" "" "only Conventional Commit types count"
eq "$(next "$(repo 'feat: a' 'docs: b' 'chore: c')")" "0.1.0" "a releasable commit counts when it is not the newest"
eq "$(next "$(repo 'chore: init' 'tag:v1.0.0' 'feat!: a' 'fix: b')")" "2.0.0" "an older breaking change still bumps major"

# --- criterion 2: workflow ------------------------------------------------------------------
wf="$(cat .gitea/workflows/release.yaml)"
has "$wf" "branches: \[main\]" "runs on pushes to main"
has "$wf" "scripts/next-version.sh" "computes the version with the script"
has "$wf" "git push origin \"v" "pushes the tag"
has "$wf" "/api/v1/repos/.*/releases" "creates the Gitea release"
has "$wf" "uses: https://github.com/osscontainertools/kaniko-action@[0-9a-f]{40}" "kaniko-action pinned by commit SHA"
has "$wf" "runs-on: kaniko" "builds in a kaniko job pod"
has "$wf" "harbor.ai.local.test/mlops/" "pushes to the Harbor project mlops"
has "$wf" "provenance: \"false\"" "plain image, no provenance index"
hasnt "$wf" "skip-tls-verify|insecure" "TLS verification stays on"
has "$(cat images/hello/Dockerfile 2>/dev/null)" "^FROM [^ ]+@sha256:" "test image images/hello with a pinned base (T-065)"

# --- criterion 3: Harbor project and robot --------------------------------------------------
tf="$(cat kubernetes/apps/harbor/tofu-ci/main.tf)"
has "$tf" 'resource "harbor_project" "mlops"' "Harbor project mlops"
has "$tf" 'resource "harbor_robot_account" "ci"' "robot account"
has "$tf" 'level *= "project"' "robot limited to one project"
hasnt "$(awk '/resource "harbor_robot_account"/,/^}/' <<<"$tf")" 'action *= "(delete|create|update|list|\*)"' "robot can only push and pull"
has "$tf" 'secret_wo *=' "robot secret set write-only"
has "$tf" 'name *= "platform/harbor/ci-robot"' "robot secret in OpenBao"
has "$tf" 'secret_name *= "HARBOR_PASSWORD"' "Gitea org secret HARBOR_PASSWORD"
has "$tf" 'variable_name *= "HARBOR_USERNAME"' "Gitea org variable HARBOR_USERNAME"
out="$(mise exec -- kubectl kustomize kubernetes/apps)"
has "$(doc Terraform harbor-ci)" "path: ./kubernetes/apps/harbor/tofu-ci" "Terraform harbor-ci"
has "$(doc Terraform harbor-ci)" "name: gitea-repos" "after the mlops organization exists"

# --- criterion 4: local CA in job pods ------------------------------------------------------
has "$(doc Certificate gitea-actions-ca)" "name: openbao" "local CA from the OpenBao issuer"
cfg="$(awk 'BEGIN{RS="---"} /\nkind: ConfigMap\n/ && /\n  name: gitea-runner-config-/' <<<"$out")"
has "$cfg" "secretName: gitea-actions-ca" "job pods mount the CA"
has "$cfg" "SSL_CERT_DIR" "Go tools (Kaniko) trust the CA"
has "$cfg" "sslCAInfo" "Git trusts the CA for Gitea"

exit "$fail"
