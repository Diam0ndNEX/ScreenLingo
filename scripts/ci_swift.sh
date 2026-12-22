#!/bin/bash
# 3.0.0: every Swift test program, several at a time (they used to run one after another, 217 s in build 137).
# Usage: scripts/ci_swift.sh [name ...]   without names: all of them. Needs macOS for memory, transport and pipeline.
set -uo pipefail
cd "$(dirname "$0")/.."
src() { bash scripts/swift_sources.sh "$@"; }
MODES="Shared/SharedTranslationWork.swift $(src TranslationSystem) Shared/CaptionFocus.swift Shared/CaptureReadiness.swift Shared/TranslationActivity.swift"
out=$(mktemp -d)

build_and_run() { local name=$1; shift; swiftc "$@" -o "$out/$name.bin" && "$out/$name.bin"; }
run() {
  case $1 in
    memory) bash scripts/test_memory.sh ;;                      # longest first
    pipeline) build_and_run pipeline Shared/*.swift $(src TextIntelligence CaptionAssembly MemoryWriter PipelineSimulation) Tests/main.swift ;;
    testruns) bash scripts/test_test_runs.sh ;;
    diagnostics) bash scripts/test_diagnostics.sh ;;
    transport) bash scripts/test_transport.sh ;;
    history) build_and_run history -parse-as-library Shared/HistoryPolicy.swift Tests/HistoryPolicy/main.swift ;;
    navigation) build_and_run navigation -parse-as-library $(src AppRouter ObjectSlice) Tests/Navigation/main.swift ;;
    modes) build_and_run modes -parse-as-library $MODES Tests/ThreeModes/main.swift ;;
    hotpath) build_and_run hotpath -parse-as-library $MODES Tests/HotPathAB/main.swift ;;
    hotpath_reference) build_and_run hotpath_reference -parse-as-library -D SCREENLINGO_REFERENCE_CONFIRMED_PROBE $MODES Tests/HotPathAB/main.swift ;;
    uimodel) build_and_run uimodel -parse-as-library Shared/CaptureReadiness.swift $(src SessionPhase) Tests/UIModel/main.swift ;;
    *) echo "unknown test $1"; return 1 ;;
  esac
}
[ $# -eq 0 ] && set -- memory pipeline testruns diagnostics transport history navigation modes hotpath hotpath_reference uimodel
slots=${CI_SWIFT_JOBS:-4}
for name in "$@"; do
  while [ "$(jobs -rp | wc -l)" -ge "$slots" ]; do sleep 0.2; done
  ( start=$SECONDS; if run "$name" >"$out/$name.log" 2>&1; then echo $((SECONDS - start)) >"$out/$name.ok"; fi ) &
done
wait
failed=0
for name in "$@"; do
  if [ -e "$out/$name.ok" ]; then echo "ok   $name ($(cat "$out/$name.ok") s)"; else
    failed=1; echo "FAIL $name"
    detail=$(grep -E "error:|FAIL|Fatal|failed" "$out/$name.log" | sort -u | head -20)
    [ -z "$detail" ] && detail=$(tail -20 "$out/$name.log")
    echo "$detail"; echo "::error title=$name::$(echo "$detail" | head -1)"
    [ -n "${GITHUB_STEP_SUMMARY:-}" ] && { echo "### $name failed"; echo '```'; echo "$detail"; echo '```'; } >>"$GITHUB_STEP_SUMMARY"
  fi
done
exit $failed
