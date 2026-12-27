#!/bin/sh
# shellcheck disable=SC2329  # cleanup_runner is invoked via trap
# Unified Phase 2 + Phase 3 test entry point.
# Runs every tests/test_*.sh suite using the invoking shell (sh/ash/dash),
# prints a combined summary, cleans temporary files, and exits nonzero on any
# failing assertion or nonzero suite exit. CI runs: ash tests/run-all.sh

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
if [ -n "${PSIPHON_TEST_BASE:-}" ]; then
    TEST_BASE=${PSIPHON_TEST_BASE%/}
elif [ -n "${TMPDIR:-}" ]; then
    TEST_BASE=${TMPDIR%/}/psiphon-keenetic-tests
else
    TEST_BASE=/tmp/psiphon-keenetic-tests
fi
[ -n "$TEST_BASE" ] || TEST_BASE=/tmp/psiphon-keenetic-tests
mkdir -p "$TEST_BASE" 2>/dev/null || true

resolve_run_shell() {
    if [ -n "${TEST_SHELL:-}" ]; then
        _rrs=$(command -v "$TEST_SHELL" 2>/dev/null || true)
        if [ -n "$_rrs" ] && [ -x "$_rrs" ]; then
            printf '%s\n' "$_rrs"
            return 0
        fi
    fi
    _rrs_comm=$(ps -o comm= -p "$$" 2>/dev/null | tr -d ' \t\r\n')
    _rrs_base=${_rrs_comm##*/}
    case "$_rrs_base" in
        dash|ash|sh)
            _rrs=$(command -v "$_rrs_base" 2>/dev/null || true)
            if [ -n "$_rrs" ] && [ -x "$_rrs" ]; then
                printf '%s\n' "$_rrs"
                return 0
            fi
            ;;
    esac
    _rrs=$(command -v sh 2>/dev/null || true)
    if [ -n "$_rrs" ] && [ -x "$_rrs" ]; then
        printf '%s\n' "$_rrs"
    else
        printf '%s\n' "/bin/sh"
    fi
}
RUN_SH=$(resolve_run_shell)
TEST_SHELL="$RUN_SH"
export TEST_SHELL

TMP_OUT=$(mktemp "$TEST_BASE/p3run.XXXXXX") || exit 1
TMP_FAIL=$(mktemp "$TEST_BASE/p3run.XXXXXX") || {
    rm -f "$TMP_OUT"
    exit 1
}
cleanup_runner() {
    rm -f "$TMP_OUT" "$TMP_FAIL"
}
trap cleanup_runner 0
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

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

printf 'TOTAL: files=%s files_failed=%s pass=%s fail=%s shell=%s\n' \
    "$files_run" "$files_failed" "$total_pass" "$total_fail" "$RUN_SH"
if [ "$files_failed" -gt 0 ] || [ "$total_fail" -gt 0 ]; then
    printf '\nFAILED TESTS:\n'
    cat "$TMP_FAIL"
    exit 1
fi
case "${0##*/}" in
    run.sh) ;;
    *) printf 'ALL SUITES PASSED\n' ;;
esac
exit 0
