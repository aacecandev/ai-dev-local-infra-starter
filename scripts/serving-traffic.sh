#!/usr/bin/env bash
# REQ-027 / T-085 — Spec: specs/requirements.md#REQ-027 (criterion 4)
# Send real passengers, picked at random from titanic.original, to the inference API: one
# /predict request each. They look like the training data, so they fill serving.predictions
# without causing drift. titanic-drift compares only when the last 24 h hold at least 50
# predictions, hence the default.
#   mise run serving:traffic           # 50 predictions
#   mise run serving:traffic -- 200    # 200 predictions
set -euo pipefail

URL="https://serving.ai.local.test/predict"

usage() {
  echo "usage: serving:traffic [count]   (count >= 1, default 50)" >&2
  exit 2
}

[[ $# -le 1 ]] || usage
count="${1:-50}"
[[ $count =~ ^[0-9]+$ && $count -ge 1 ]] || usage

cols="'pclass', pclass, 'sex', sex, 'age', age, 'sib_sp', sib_sp, 'parch', parch, 'fare', fare, 'embarked', embarked"
query="SELECT json_build_object($cols) FROM titanic.original ORDER BY random() LIMIT $count"
passengers="$(kubectl -n datasets exec datasets-db-1 -c postgres -- \
  psql -U postgres -d datasets -tA -c "$query")"
[[ -n $passengers ]] || { echo "no passengers in titanic.original: has titanic-load-db run?" >&2; exit 1; }

sent=0
while IFS= read -r p; do
  # -sS: no progress bar, but curl still prints why a request failed (DNS, TLS, HTTP status).
  if ! curl -sS -o /dev/null --fail "$URL" -H 'Content-Type: application/json' -d "{\"passengers\": [$p]}"; then
    echo "request $((sent + 1)) failed after $sent sent; passenger: $p" >&2
    exit 1
  fi
  sent=$((sent + 1))
done <<<"$passengers"

echo "Sent $sent predictions to $URL."
echo "Run the drift check now instead of waiting for the hour:"
echo "  mise exec -- kubectl -n prefect exec deploy/prefect-worker -- prefect deployment run titanic-drift/titanic-drift"
