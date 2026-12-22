#!/bin/bash
# 3.0.0: every Python check at once. A new scripts/test_*.py needs no workflow change.
set -uo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
for t in scripts/test_*.py; do
  n=$(basename "$t" .py)
  ( if python3 "$t" >"$out/$n.log" 2>&1; then touch "$out/$n.ok"; fi ) &
done
( if python3 scripts/make_settings_index.py --check >"$out/settings_index.log" 2>&1; then touch "$out/settings_index.ok"; fi ) &
wait
failed=0
for log in "$out"/*.log; do
  n=$(basename "$log" .log)
  if [ -e "$out/$n.ok" ]; then echo "ok   $n"; else
    failed=1; echo "FAIL $n"; tail -25 "$log"
    echo "::error title=$n::$(tail -1 "$log")"
    [ -n "${GITHUB_STEP_SUMMARY:-}" ] && { echo "### $n failed"; echo '```'; tail -25 "$log"; echo '```'; } >>"$GITHUB_STEP_SUMMARY"
  fi
done
exit $failed
