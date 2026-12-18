#!/bin/sh
# shellcheck disable=SC2329  # cleanup_runner is invoked via trap
# Run the complete Phase 2 functional test suite under POSIX sh / dash.
# Every test file creates its own isolated PSIPHON_ROOT under the approved
# temporary directory and removes all spawned processes/roots on exit.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
TEST_BASE="/private/var/folders/35/28mhgl0j3wj7j9gt2v51d6xw0000gn/T/opencode"
mkdir -p "$TEST_BASE" 2>/dev/null || true

if [ -x /bin/dash ]; then
    RUN_SH=/bin/dash
elif command -v dash >/dev/null 2>&1; then
    RUN_SH=dash
else
    RUN_SH=/bin/sh
fi

TMP_OUT=$(mktemp "$TEST_BASE/p2run.XXXXXX") || exit 1
TMP_FAIL=$(mktemp "$TEST_BASE/p2run.XXXXXX") || {
    rm -f "$TMP_OUT"
    exit 1
}
cleanup_runner() {
    rm -f "$TMP_OUT"
    # TMP_FAIL must survive until the final summary has been printed.
}
trap cleanup_runner 0
trap 'exit 130' INT
trap 'exit 143' TERM

total_pass=0
total_fail=0
files_run=0
files_failed=0

for _test in "$TESTS_DIR"/test_*.sh; do
    [ -f "$_test" ] || continue
    _base=$(basename "$_test")
    files_run=$((files_run + 1))
    printf '===== %s =====\n' "$_base"
    "$RUN_SH" "$_test" > "$TMP_OUT" 2>&1
    _rc=$?
    cat "$TMP_OUT"
    _pass=$(awk '/^ok: / { n++ } END { print n + 0 }' "$TMP_OUT")
    _fail=$(awk '/^not ok: / { n++ } END { print n + 0 }' "$TMP_OUT")
    total_pass=$((total_pass + _pass))
    total_fail=$((total_fail + _fail))
    if [ "$_fail" -gt 0 ]; then
        awk -v f="$_base" '/^not ok: / { print f ": " $0 }' "$TMP_OUT" >> "$TMP_FAIL"
    fi
    if [ "$_rc" -ne 0 ]; then
        files_failed=$((files_failed + 1))
        if [ "$_fail" -eq 0 ]; then
            printf '%s: exited with status %s without a failing assertion\n' \
                "$_base" "$_rc" >> "$TMP_FAIL"
            printf '\n%s exited with status %s\n' "$_base" "$_rc"
        fi
    fi
    printf '\n'
done

printf 'TOTAL: files=%s files_failed=%s pass=%s fail=%s\n' \
    "$files_run" "$files_failed" "$total_pass" "$total_fail"
if [ "$files_failed" -gt 0 ] || [ "$total_fail" -gt 0 ]; then
    printf '\nFAILED TESTS:\n'
    cat "$TMP_FAIL"
    rm -f "$TMP_FAIL"
    exit 1
fi
rm -f "$TMP_FAIL"
exit 0
