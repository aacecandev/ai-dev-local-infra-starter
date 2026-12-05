#!/usr/bin/env bash
# REQ-028 / T-078 — Spec: specs/requirements.md#REQ-028 (criterion 4)
# Start the titanic-synthetic deployment in the cluster's Prefect: it generates synthetic
# passengers (TVAE), loads them into datasets-db, rebuilds titanic.joined and retrains.
#   mise run titanic:synthetic                 # 891 rows, random seed
#   mise run titanic:synthetic -- 2000         # 2000 rows
#   mise run titanic:synthetic -- 2000 42      # reproducible run
set -euo pipefail

usage() {
  echo "usage: titanic:synthetic [rows] [seed]   (rows >= 1, default 891; seed >= 0, default random)" >&2
  exit 2
}

[[ $# -le 2 ]] || usage
rows="${1:-891}"
seed="${2:-}"
[[ $rows =~ ^[0-9]+$ && $rows -ge 1 ]] || usage
[[ -z $seed || $seed =~ ^[0-9]+$ ]] || usage

args=(prefect deployment run titanic-synthetic/titanic-synthetic --param "num_rows=$rows")
[[ -n $seed ]] && args+=(--param "seed=$seed")

echo "Starting titanic-synthetic: $rows rows, seed ${seed:-random}"
kubectl -n prefect exec deploy/prefect-worker -- "${args[@]}"
echo "Follow it at https://prefect.ai.local.test (flow titanic-synthetic, then titanic-load-db and titanic-train)."
