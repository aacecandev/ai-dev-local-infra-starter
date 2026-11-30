#!/usr/bin/env bash
# REQ-004 / T-016 — Spec: specs/requirements.md#REQ-004
# A Job declares the `datasets` bucket, a policy scoped to it and the `jupyter` user; the
# user's key is generated in the cluster and copied to OpenBao.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/platform-config)"

es="$(doc ExternalSecret rustfs-jupyter)"
has "$es" "refreshPolicy: CreatedOnce" "jupyter key generated once"
has "$es" "accessKey: jupyter" "access key is the jupyter user"
ps="$(doc PushSecret rustfs-jupyter)"
has "$ps" "remoteKey: platform/rustfs/jupyter$" "jupyter key copied to secret/platform/rustfs/jupyter"
has "$ps" "updatePolicy: IfNotExists" "never overwrites the OpenBao entry"

cm="$(doc ConfigMap rustfs-provision)"
has "$cm" 'BUCKET="?datasets' "bucket datasets"
has "$cm" "add-canned-policy\?name=datasets-rw" "policy datasets-rw"
has "$cm" 'arn:aws:s3:::datasets/\*' "policy scoped to the datasets bucket"
has "$cm" "add-user\?accessKey=" "creates the jupyter user"
has "$cm" "idp/builtin/policy/attach" "attaches the policy to the user"
has "$cm" "aws-sigv4" "admin API calls are SigV4-signed"

job="$(doc Job rustfs-provision)"
has "$job" "image: curlimages/curl:8.23.0" "Job uses curl 8.23.0"
has "$job" "kustomize.toolkit.fluxcd.io/force: enabled" "Flux recreates the Job when it changes"
has "$job" "name: rustfs-root" "Job authenticates with the root credentials"
has "$job" "name: rustfs-jupyter" "Job reads the jupyter key"
has "$job" "type: RuntimeDefault" "seccomp RuntimeDefault (restricted)"
has "$job" "- ALL" "capabilities dropped (restricted)"
exit $fail
