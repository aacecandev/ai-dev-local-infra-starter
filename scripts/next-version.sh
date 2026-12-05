#!/usr/bin/env bash
# REQ-024 / T-064 — Spec: specs/requirements.md#REQ-024
# Print the next semantic version (without "v") from the Conventional Commits since the highest
# vX.Y.Z tag reachable from HEAD; print nothing when no commit calls for a release.
#   breaking change ("type!:" or a "BREAKING CHANGE:" footer) -> major
#   feat -> minor; fix, perf -> patch; anything else -> no release
# Without a tag the base is 0.0.0. Run inside the repository (full history and tags).
set -euo pipefail

last="$(git tag --merged HEAD --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | head -n1)"
if [ -n "$last" ]; then
  range="$last..HEAD"
  base="${last#v}"
else
  range="HEAD"
  base="0.0.0"
fi

bump=0 # 0 none, 1 patch, 2 minor, 3 major
breaking_re='^[a-z]+(\([^)]*\))?!: '
feat_re='^feat(\([^)]*\))?: '
fix_re='^(fix|perf)(\([^)]*\))?: '
while IFS= read -r -d '' msg; do
  msg="${msg#"${msg%%[!$'\n']*}"}" # git log puts a newline before every record but the first
  subject="${msg%%$'\n'*}"
  if [[ $subject =~ $breaking_re ]] || grep -qE '^BREAKING[ -]CHANGE: ' <<<"$msg"; then
    bump=3
  elif [[ $subject =~ $feat_re ]]; then
    if ((bump < 2)); then bump=2; fi
  elif [[ $subject =~ $fix_re ]]; then
    if ((bump < 1)); then bump=1; fi
  fi
done < <(git log --format='%B%x00' "$range")

IFS=. read -r major minor patch <<<"$base"
case "$bump" in
  3) echo "$((major + 1)).0.0" ;;
  2) echo "$major.$((minor + 1)).0" ;;
  1) echo "$major.$minor.$((patch + 1))" ;;
  *) ;;
esac
