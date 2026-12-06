#!/usr/bin/env bash
# REQ-027 / T-085 — Spec: specs/requirements.md#REQ-027 (criterion 4)
# mise run serving:traffic sends real passengers to /predict. Runs scripts/serving-traffic.sh
# with fake kubectl and curl: touches nothing real.
# Checks are eval-ed strings: single quotes and helpers used only inside them are intended.
# shellcheck disable=SC2016,SC2034,SC2329
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
# kubectl: logs its arguments and prints one JSON passenger per requested row (LIMIT n).
cat > "$tmp/bin/kubectl" <<'K'
#!/usr/bin/env bash
echo "kubectl $*" >> "$LOG"
n="$(grep -oE 'LIMIT [0-9]+' <<<"$*" | awk '{print $2}')"
for _ in $(seq "${ROWS_AVAILABLE:-$n}"); do
  echo '{"pclass" : 3, "sex" : "male", "age" : 22, "sib_sp" : 1, "parch" : 0, "fare" : 7.25, "embarked" : "S"}'
done
K
cat > "$tmp/bin/curl" <<'C'
#!/usr/bin/env bash
echo "curl $*" >> "$LOG"
[[ -n "${CURL_FAIL:-}" ]] && exit 22
exit 0
C
chmod +x "$tmp/bin/"*
export LOG="$tmp/log" PATH="$tmp/bin:$PATH"
run() { : > "$LOG"; "$repo/scripts/serving-traffic.sh" "$@" > "$tmp/out" 2>&1; }
fail=0
t() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
posts() { grep -c '^curl .*https://serving.ai.local.test/predict' "$LOG" || true; }

run && rc=0 || rc=$?
t "default run succeeds"                     '[[ $rc == 0 ]]'
t "default sends 50 predictions"             '[[ $(posts) == 50 ]]'
t "passengers come from titanic.original"    'grep -q "^kubectl -n datasets exec datasets-db-1 -c postgres .*FROM titanic.original.*ORDER BY random() LIMIT 50" "$LOG"'
t "each request carries one passenger"       'grep -q "\"passengers\": *\[{\"pclass\" : 3" "$LOG"'
t "requests fail on HTTP errors"             'grep "^curl .*/predict" "$LOG" | head -1 | grep -q -- "--fail"'
t "prints the next step (drift run)"         'grep -q "titanic-drift/titanic-drift" "$tmp/out"'

run 7 && rc=0 || rc=$?
t "count argument sets the number"           '[[ $rc == 0 && $(posts) == 7 ]]'

for bad in 0 abc "5 6"; do
  # shellcheck disable=SC2086
  run $bad && rc=0 || rc=$?
  t "rejects '$bad' with usage"              '[[ $rc == 2 ]] && grep -q usage "$tmp/out" && [[ $(posts) == 0 ]]'
done

CURL_FAIL=1 run 3 && rc=0 || rc=$?
t "a failed request fails the task"          '[[ $rc != 0 ]] && grep -q "request 1 failed after 0 sent" "$tmp/out"'
t "curl errors are shown"                    'grep "^curl .*/predict" "$LOG" | head -1 | grep -q -- "-sS"'

ROWS_AVAILABLE=0 run 5 && rc=0 || rc=$?
t "no passengers in the table fails"         '[[ $rc != 0 ]] && grep -q "titanic.original" "$tmp/out"'

exit "$fail"
