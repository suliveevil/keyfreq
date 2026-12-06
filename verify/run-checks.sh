#!/usr/bin/env bash
# Everything that does not need Java: the ERT suites, the documentation
# anchors and the pure-Python model checker.  TLC is run as well when a
# tla2tools.jar is available, but its absence is not a failure.
#
#   ./verify/run-checks.sh

set -u

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 1

status=0

for suite in test/keyfreq-tests.el test/keyfreq-html-tests.el test/keyfreq-ert-tests.el test/keyfreq-property-tests.el test/keyfreq-fast-tests.el test/keyfreq-adversarial-tests.el; do
    echo "== $suite =="
    out=$(emacs -Q --batch -l "$suite" -f ert-run-tests-batch-and-exit 2>&1)
    rc=$?
    printf '%s\n' "$out" | tail -2
    if [ "$rc" -ne 0 ]; then
        status=1
    fi
done

echo
echo "== documentation anchors =="
python3 verify/py/check_anchors.py || status=1

echo
echo "== TLA+ models (pure Python, no JVM) =="
python3 verify/py/modelcheck.py || status=1

echo
jar=${TLA_JAR:-/tmp/tla2tools.jar}
if [ -f "$jar" ]; then
    echo "== TLA+ models (TLC) =="
    TLA_JAR="$jar" ./verify/run-tlc.sh || status=1
else
    echo "== TLA+ models (TLC) skipped: no tla2tools.jar =="
    echo "   set TLA_JAR=/path/to/tla2tools.jar to run it as well"
fi

echo
if [ "$status" -eq 0 ]; then
    echo "All checks passed."
else
    echo "Some checks failed." >&2
fi
exit "$status"
