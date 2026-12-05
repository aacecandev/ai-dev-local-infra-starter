#!/usr/bin/env bash
# REQ-023 / T-062 — Spec: specs/requirements.md#REQ-023
# Gitea Actions with a runner in Kubernetes mode (one unprivileged pod per job).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"

# --- criterion 1: Actions on ----------------------------------------------------------------
gitea="$(doc HelmRelease gitea)"
has "$(grep -A3 '^        actions:' <<<"$gitea")" "ENABLED: true" "Gitea Actions enabled"
has "$(grep -A3 '^        actions:' <<<"$gitea")" "DEFAULT_ACTIONS_URL: github" "actions without a host come from github.com"

# --- criterion 2: registration token from OpenBao -------------------------------------------
tf="$(cat kubernetes/apps/gitea/tofu/main.tf)"
has "$tf" 'name *= "platform/gitea/runner-token"' "tofu writes platform/gitea/runner-token"
len="$(awk '/ephemeral "random_password" "runner_token"/,/}/' <<<"$tf" | grep -oE 'length *= *[0-9]+' | grep -oE '[0-9]+$' || echo 0)"
if [ "$len" -ge 32 ]; then ok "token of at least 32 characters ($len)"; else no "token of at least 32 characters"; fi
for ns in gitea gitea-actions; do
  es="$(awk -v n="  namespace: $ns" 'BEGIN{RS="---"} /\nkind: ExternalSecret\n/ && /\n  name: gitea-runner-token\n/ && index($0, "\n" n "\n")' <<<"$out")"
  has "$es" "key: platform/gitea/runner-token" "ExternalSecret gitea-runner-token in $ns"
done
has "$(grep -A4 'name: GITEA_RUNNER_REGISTRATION_TOKEN$' <<<"$gitea")" "name: gitea-runner-token" "Gitea reads the global token"

# --- criterion 3: runner in Kubernetes mode -------------------------------------------------
sts="$(doc StatefulSet gitea-runner)"
has "$sts" "namespace: gitea-actions" "runner in gitea-actions"
has "$sts" "image: docker.gitea.com/runner:[0-9.]+@sha256:" "runner image pinned by tag and digest"
has "$sts" "value: https://gitea.ai.local.test$" "runner registers with the public URL (jobs clone over HTTPS, T-065)"
has "$sts" "secretName: gitea-actions-ca" "runner trusts the local CA"
has "$(grep -A4 'name: GITEA_RUNNER_REGISTRATION_TOKEN$' <<<"$sts")" "name: gitea-runner-token" "runner registers with the token from OpenBao"
# Generated with a hash suffix.
cfg="$(awk 'BEGIN{RS="---"} /\nkind: ConfigMap\n/ && /\n  name: gitea-runner-config-/' <<<"$out")"
has "$cfg" "kubernetes://" "labels use the kubernetes:// scheme"
hasnt "$cfg" "docker://|:host" "no Docker or host labels"
has "$cfg" "namespace: gitea-actions" "job pods in gitea-actions"
role="$(doc Role gitea-runner)"
has "$role" "pods/exec" "Role allows pod exec"
hasnt "$role" '"\*"|- \*|deployments|serviceaccounts|roles' "Role grants nothing beyond pods and secrets"
has "$(doc RoleBinding gitea-runner)" "name: gitea-runner" "RoleBinding to the runner ServiceAccount"

# --- criterion 4: Pod Security --------------------------------------------------------------
has "$(doc Namespace gitea-actions)" "pod-security.kubernetes.io/enforce: baseline" "namespace gitea-actions is baseline"
has "$sts" "runAsNonRoot: true" "runner runs as non-root"
has "$cfg" "automountServiceAccountToken: false" "job pods get no ServiceAccount token"

exit "$fail"
