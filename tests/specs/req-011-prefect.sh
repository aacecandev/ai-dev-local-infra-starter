#!/usr/bin/env bash
# REQ-011 / T-036, T-037 — Spec: specs/requirements.md#REQ-011
# Prefect server + process worker; Titanic ingest and manual SDV synthetic flows.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

# --- criterion 1: server, database, route ---------------------------------------------------
out="$(mise exec -- kubectl kustomize kubernetes/apps)"
has "$out" "^  - prefect$|name: prefect$" "apps renders prefect"
has "$(doc Namespace prefect)" "pod-security.kubernetes.io/enforce: restricted" "namespace prefect is restricted"
db="$(doc Cluster prefect-db)"
has "$db" "name: prefect-db-credentials" "CNPG prefect-db bootstraps with credentials from OpenBao"
has "$db" "storageClass: openebs-hostpath" "database on openebs-hostpath"
has "$(doc ExternalSecret prefect-db-credentials)" "key: platform/prefect/db" "DB credentials read from platform/prefect/db"
conn="$(doc ExternalSecret prefect-db-connection)"
has "$conn" "connection-string: .*postgresql\+asyncpg://.*@prefect-db-rw.prefect.svc:5432/app" "connection string points at prefect-db-rw"
has "$(doc Terraform prefect)" "path: ./kubernetes/apps/prefect/tofu" "Terraform prefect generates the DB credentials"
srv="$(doc HelmRelease prefect-server)"
has "$srv" "version: 2026.11.30193956" "prefect-server chart pinned"
has "$(grep -A1 '^    postgresql:' <<<"$srv")" "enabled: false" "bundled postgresql disabled"
has "$(grep -A2 '^    secret:' <<<"$srv")" "create: false" "server uses the existing connection Secret"
has "$(doc ExternalSecret prefect-auth)" "key: platform/prefect/admin" "basic auth from platform/prefect/admin"
has "$(grep -A2 'basicAuth:' <<<"$srv")" "existingSecret: prefect-auth" "server requires basic auth"
has "$(doc HTTPRoute prefect)" "prefect.ai.local.test" "HTTPRoute prefect.ai.local.test"

# --- criterion 4: worker identity -----------------------------------------------------------
wrk="$(doc HelmRelease prefect-worker)"
has "$wrk" "version: 2026.11.30193956" "prefect-worker chart pinned"
has "$wrk" "type: process" "process worker"
has "$(grep -A2 'basicAuth:' <<<"$wrk")" "existingSecret: prefect-auth" "worker authenticates to the server"
has "$wrk" "apiConfig: selfHostedServer" "worker talks to the in-cluster server"
has "$(grep -A1 "name: S3_CREDENTIALS_PATH" <<<"$wrk")" "value: platform/rustfs/prefect$" "worker reads S3 keys from platform/rustfs/prefect"
hasnt "$wrk" "AWS_ACCESS_KEY_ID|AWS_SECRET_ACCESS_KEY" "no AWS keys in the worker environment"
bao="$(cat kubernetes/infra-platform/openbao/helmrelease.yaml)"
has "$bao" 'initialize "prefect"' "OpenBao initialize block prefect"
has "$(sed -n '/initialize "prefect"/,/^          }$/p' <<<"$bao")" 'path "secret/data/platform/rustfs/prefect"' "policy prefect reads its S3 keys"
out="$(mise exec -- kubectl kustomize kubernetes/platform-config)"
has "$(doc Tenant rustfs)" "name: rustfs-prefect" "RustFS user prefect"
has "$(doc ExternalSecret rustfs-prefect)" "key: platform/rustfs/prefect" "rustfs-prefect from OpenBao"
has "$(cat kubernetes/platform-config/rustfs/tofu/main.tf)" 'name *= "platform/rustfs/prefect"' "tofu generates platform/rustfs/prefect"

# --- criteria 2, 3: flows -------------------------------------------------------------------
flows=kubernetes/apps/prefect/flows/titanic.py
has "$(cat "$flows")" "4a437fde05fe5264e1701a7387ac6fb75393772ba38bb2c9c566405af5af4bd7" "ingest verifies the pinned SHA-256"
has "$(cat kubernetes/apps/prefect/flows/synthetic.py)" "TVAESynthesizer" "synthetic uses SDV (TVAE by default, REQ-028)"
out="$(mise exec -- kubectl kustomize kubernetes/apps)"
has "$(doc Job prefect-register)" "register.py" "registration Job"
has "$(doc Job prefect-register)" "name: prefect-flows-register-[a-z0-9]+$" "Job mounts the hash-suffixed flows, so a flow change re-registers"
has "$(cat "$flows")" "seed: int \| None = None" "titanic-synthetic takes an optional seed"
has "$(doc ConfigMap prefect-flows)" "--hash=sha256:" "worker installs hash-locked requirements"
has "$wrk" "--require-hashes --no-deps" "pip refuses unpinned or unhashed packages"
# Flow unit tests (criteria 2, 3), including a real SDV fit, against flows/uv.lock (the same pins
# the worker installs). The environment lives outside the worktree.
venv="${XDG_CACHE_HOME:-$HOME/.cache}/ai-dev-local-infra-starter/prefect-flows-venv"
if log="$(cd kubernetes/apps/prefect/flows && PYTHONDONTWRITEBYTECODE=1 UV_PROJECT_ENVIRONMENT="$venv" \
  mise exec -- uv run -q --frozen python -m pytest -q -p no:cacheprovider 2>&1)"; then
  ok "flow unit tests pass"
else
  no "flow unit tests pass"
  tail -20 <<<"$log"
fi
exit $fail
