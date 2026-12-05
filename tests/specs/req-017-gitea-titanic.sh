#!/usr/bin/env bash
# REQ-017 / T-051 — Spec: specs/requirements.md#REQ-017
# Organization mlops, repository mlops/titanic writable by jupyter, main protected.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"
tf="$(doc Terraform gitea-repos)"
has "$tf" "path: ./kubernetes/apps/gitea/tofu-repos" "Terraform gitea-repos runs the repos module"
has "$tf" "- name: gitea-users" "after the jupyter user exists"

mod="$(cat kubernetes/apps/gitea/tofu-repos/main.tf)"
block() { awk -v r="resource \"$1\"" 'index($0, r) {f=1} f {print} f && /^}/ {exit}' <<<"$mod"; }
has "$mod" 'source = "go-gitea/gitea", version = "0.8.1"' "provider pinned like the other Gitea modules"
has "$(block gitea_org)" 'name *= "mlops"' "organization mlops"
repo="$(block gitea_repository)"
has "$repo" 'name *= "titanic"' "repository titanic"
has "$repo" 'username *= gitea_org.mlops.name' "owned by mlops"
has "$repo" 'private *= true' "private"
# REQ-022 / T-063: a one-time copy of this repository from GitHub, not a mirror.
has "$repo" 'migration_clone_address *= "https://github.com/aacecandev/ai-dev-local-infra-starter.git"' "cloned from this repository on GitHub"
has "$repo" 'migration_service *= "git"' "plain git migration (public repository, no token)"
has "$repo" 'mirror *= false' "a copy, not a mirror"
hasnt "$repo" 'auto_init *= true' "not initialized empty (the migration brings the content)"
has "$repo" 'default_branch *= "main"' "default branch main"
collab="$(block gitea_repository_collaborator)"
has "$collab" 'username *= "jupyter"' "jupyter is a collaborator"
has "$collab" 'permission *= "write"' "with write permission"
prot="$(block gitea_repository_branch_protection)"
has "$prot" 'rule_name *= "main"' "main is protected (no force push, no deletion)"
has "$prot" 'enable_push *= true' "normal pushes to main stay allowed"
hasnt "$mod" 'resource "(random_password|gitea_user|gitea_token)"' "no secret in this state (admin read ephemerally)"
exit $fail
