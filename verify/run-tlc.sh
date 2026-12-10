#!/usr/bin/env bash
# Run every TLA+ model twice: the fixed configuration must have no error,
# the buggy one must violate the invariant named in verify/README.md.
#
# TLA_JAR defaults to /tmp/tla2tools.jar.  Point it at tla2tools.jar from
# https://github.com/tlaplus/tlaplus/releases if it lives elsewhere.

set -u

JAR=${TLA_JAR:-/tmp/tla2tools.jar}
if [ ! -f "$JAR" ]; then
    echo "tla2tools.jar not found: $JAR" >&2
    echo "Set TLA_JAR=/path/to/tla2tools.jar and run again." >&2
    exit 1
fi

cd "$(dirname "$0")/tla" || exit 1

run_fixed() {
    module=$1
    cfg=$2
    echo "== $module (fixed) =="
    out=$(java -cp "$JAR" tlc2.TLC -config "$cfg" -deadlock "$module.tla" 2>&1)
    if ! printf '%s\n' "$out" | grep -q "No error has been found"; then
        printf '%s\n' "$out" | tail -20
        echo "FAILED: $module fixed configuration did not pass" >&2
        return 1
    fi
    printf '%s\n' "$out" | grep -E "distinct states found|depth of the complete"
}

run_buggy() {
    module=$1
    cfg=$2
    invariant=$3
    echo "== $module (buggy: expect $invariant) =="
    out=$(java -cp "$JAR" tlc2.TLC -config "$cfg" -deadlock "$module.tla" 2>&1)
    if ! printf '%s\n' "$out" | grep -q "Invariant $invariant is violated\|Temporal property $invariant was violated"; then
        printf '%s\n' "$out" | tail -20
        echo "FAILED: $module buggy configuration did not violate $invariant" >&2
        return 1
    fi
    printf '%s\n' "$out" | grep -E "violated|distinct states found"
}

status=0
run_fixed KeyfreqCapture KeyfreqCapture.cfg || status=1
run_buggy KeyfreqCapture KeyfreqCapture-bug-guard.cfg PromptCountedOnce || status=1
run_buggy KeyfreqCapture KeyfreqCapture-bug-mode.cfg CountsAttributedCorrectly || status=1
run_fixed KeyfreqStore KeyfreqStore.cfg || status=1
run_buggy KeyfreqStore KeyfreqStore-bug.cfg DurableEqualsAccepted || status=1
run_fixed KeyfreqCompact KeyfreqCompact.cfg || status=1
run_buggy KeyfreqCompact KeyfreqCompact-bug.cfg NoAccumulation || status=1
run_fixed KeyfreqLock KeyfreqLock.cfg || status=1
run_buggy KeyfreqLock KeyfreqLock-bug.cfg MutualExclusion || status=1
run_fixed KeyfreqIndex KeyfreqIndex.cfg || status=1
run_buggy KeyfreqIndex KeyfreqIndex-bug.cfg AuditMatches || status=1

rm -rf states
rm -f *_TTrace_*.tla *_TTrace_*.bin

if [ "$status" -eq 0 ]; then
    echo "All models behaved as expected."
else
    echo "Some models did not behave as expected." >&2
fi
exit "$status"
