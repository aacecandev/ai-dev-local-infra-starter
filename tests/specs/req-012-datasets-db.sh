#!/usr/bin/env bash
# REQ-012 / T-039, T-040 — Spec: specs/requirements.md#REQ-012
# PostgreSQL datasets-db with owner and read-only reader; titanic-load-db flow.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }
doc() { awk -v k="kind: $1" -v n="  name: $2" 'BEGIN{RS="---"} index($0, "\n" k "\n") && index($0, "\n" n "\n")' <<<"$out"; }

out="$(mise exec -- kubectl kustomize kubernetes/apps)"

# --- criterion 1: database, roles, credentials ----------------------------------------------
has "$(doc Namespace datasets)" "pod-security.kubernetes.io/enforce: restricted" "namespace datasets is restricted"
db="$(doc Cluster datasets-db)"
has "$db" "database: datasets" "database datasets"
has "$db" "owner: app" "owner app"
has "$db" "name: datasets-db-owner" "owner credentials from OpenBao"
has "$db" "storageClass: openebs-hostpath" "database on openebs-hostpath"
has "$db" "CREATE SCHEMA titanic AUTHORIZATION app" "schema titanic owned by app"
sql="$(tr -s " \n" " " <<<"$db")"
has "$sql" "IN SCHEMA titanic GRANT SELECT ON TABLES TO jupyter, reader" "jupyter and reader get SELECT on titanic tables by default"
has "$sql" "CREATE SCHEMA features AUTHORIZATION jupyter" "schema features owned by jupyter (feature engineering)"
has "$sql" "FOR ROLE jupyter IN SCHEMA features GRANT SELECT ON TABLES TO reader" "reader gets SELECT on features tables"
hasnt "$sql" "GRANT (ALL|INSERT|UPDATE|DELETE|CREATE)[^-]* TO (jupyter|reader)" "no write privilege on titanic for jupyter or reader"
roles="$(sed -n '/roles:/,/storage:/p' <<<"$db")"
for r in jupyter reader; do
  has "$roles" "name: $r$" "managed role $r"
  has "$roles" "name: datasets-db-$r$" "$r password from OpenBao"
done
has "$(doc ExternalSecret datasets-db-owner)" "key: platform/datasets-db/owner" "owner from platform/datasets-db/owner"
has "$(doc ExternalSecret datasets-db-reader)" "key: platform/datasets-db/reader" "reader from platform/datasets-db/reader"
has "$(doc ExternalSecret datasets-db-jupyter)" "key: platform/datasets-db/jupyter" "jupyter from platform/datasets-db/jupyter"
has "$(doc Terraform datasets-db)" "path: ./kubernetes/apps/datasets-db/tofu" "Terraform datasets-db generates the credentials"
tf="$(cat kubernetes/apps/datasets-db/tofu/main.tf)"
has "$tf" 'name *= "platform/datasets-db/owner"' "tofu writes the owner"
has "$tf" 'name *= "platform/datasets-db/reader"' "tofu writes the reader"
has "$tf" 'name *= "platform/datasets-db/jupyter"' "tofu writes the jupyter role"

# --- criterion 4: who reads which credentials -----------------------------------------------
bao="$(cat kubernetes/infra-platform/openbao/helmrelease.yaml)"
has "$(sed -n '/initialize "prefect"/,/^          }$/p' <<<"$bao")" 'path "secret/data/platform/datasets-db/owner"' "policy prefect reads the owner"
has "$(sed -n '/initialize "jupyter"/,/^          }$/p' <<<"$bao")" 'path "secret/data/platform/datasets-db/jupyter"' "policy jupyter reads its database role"
hasnt "$(sed -n '/initialize "jupyter"/,/^          }$/p' <<<"$bao")" 'datasets-db/(owner|reader)' "policy jupyter cannot read the owner or reader"
wrk="$(doc HelmRelease prefect-worker)"
has "$(grep -A1 'name: DATASETS_DB_CREDENTIALS_PATH' <<<"$wrk")" "value: platform/datasets-db/owner$" "worker uses the owner path"
has "$(grep -A1 'name: DATASETS_DB_HOST' <<<"$wrk")" "value: datasets-db-rw.datasets.svc$" "worker points at datasets-db-rw"
jup="$(doc Deployment jupyter)"
has "$(grep -A1 'name: DATASETS_DB_CREDENTIALS_PATH' <<<"$jup")" "value: platform/datasets-db/jupyter$" "JupyterLab uses the jupyter role"
hasnt "$jup$wrk" "PGPASSWORD|DATASETS_DB_PASSWORD" "no database password in a pod environment"

# --- criteria 2, 3: flow --------------------------------------------------------------------
flows=kubernetes/apps/prefect/flows
has "$(cat $flows/titanic.py)" '@flow\(name="titanic-load-db"\)' "flow titanic-load-db"
has "$(cat $flows/register.py)" 'name="titanic-load-db"' "deployment titanic-load-db registered"
has "$(cat $flows/requirements.txt)" "^psycopg-binary==" "worker installs psycopg"
exit $fail
