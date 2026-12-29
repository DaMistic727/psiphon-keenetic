#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2086  # file lists are fixed whitespace-separated paths
# shellcheck disable=SC2016  # literal audit pattern strings
# Coverage (Phase 3): final BusyBox/POSIX audit across production scripts,
# install.sh, tests and workflow shell blocks — syntax -n, shellcheck -s sh
# (when available), no bashisms/jq/flock/date -d/GNU-only sed/grep flags or
# /bin/bash, /proc cmdline via tr pipeline, daemon sleep & wait, Alpine
# BusyBox ash test job, no hardcoded private test base or /bin/dash dependency.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

PROD_FILES="install.sh uninstall.sh bin/psiphon etc/init.d/S99psiphon sbin/psiphon-run sbin/psiphon-supervisor sbin/psiphon-watchdog sbin/psiphon-watchdogd lib/ui.sh lib/i18n.sh lib/countries.sh lib/tui.sh lib/report.sh lib/speedtest.sh tools/sync-ui.sh"
WORKFLOW_FILES=".github/workflows/build-psiphon.yml"

REL_TESTS=""
for _at_f in "$TESTS_DIR"/*.sh; do
    _at_base=$(basename "$_at_f")
    case "$_at_base" in
        # Static/gate tests intentionally contain forbidden-pattern strings.
        test_static.sh|test_p3_audit.sh|compat_gate.sh) continue ;;
    esac
    REL_TESTS="$REL_TESTS tests/$_at_base"
done

create_root

# ---------------------------------------------------------------------------
# 1. install.sh / run-all presence and executable; syntax -n
# ---------------------------------------------------------------------------
printf '\n--- Phase 3 files and POSIX shell syntax checks ---\n'
if [ -f "$REPO_DIR/install.sh" ]; then
    pass "install.sh exists at repo root"
else
    fail "install.sh exists at repo root"
fi
if [ -x "$REPO_DIR/tests/run-all.sh" ]; then
    pass "tests/run-all.sh is executable"
else
    fail "tests/run-all.sh is executable"
fi
SYNTAX_SH="$TEST_SHELL_BIN"
for _at_f in $PROD_FILES; do
    if [ ! -f "$REPO_DIR/$_at_f" ]; then
        fail "$SYNTAX_SH -n $_at_f (missing)"
        continue
    fi
    if "$SYNTAX_SH" -n "$REPO_DIR/$_at_f" > "$ROOT/at.out" 2>&1; then
        pass "$SYNTAX_SH -n $_at_f"
    else
        fail "$SYNTAX_SH -n $_at_f: $(head -n 3 "$ROOT/at.out" | tr '\n' ' ')"
    fi
done
for _at_f in "$TESTS_DIR"/*.sh; do
    _at_base=$(basename "$_at_f")
    if "$SYNTAX_SH" -n "$_at_f" > "$ROOT/at.out" 2>&1; then
        pass "$SYNTAX_SH -n tests/$_at_base"
    else
        fail "$SYNTAX_SH -n tests/$_at_base: $(head -n 3 "$ROOT/at.out" | tr '\n' ' ')"
    fi
done

# ---------------------------------------------------------------------------
# 2. shellcheck -s sh on production scripts, install.sh and tests
# ---------------------------------------------------------------------------
printf '\n--- shellcheck -s sh ---\n'
if command -v shellcheck >/dev/null 2>&1; then
    for _at_f in $PROD_FILES; do
        if [ ! -f "$REPO_DIR/$_at_f" ]; then
            fail "shellcheck $_at_f (missing)"
            continue
        fi
        if shellcheck -s sh "$REPO_DIR/$_at_f" > "$ROOT/at.sc" 2>&1; then
            pass "shellcheck -s sh $_at_f"
        else
            fail "shellcheck -s sh $_at_f: $(head -n 5 "$ROOT/at.sc" | tr '\n' ' ')"
        fi
    done
    for _at_f in "$TESTS_DIR"/*.sh; do
        _at_base=$(basename "$_at_f")
        if shellcheck -s sh "$_at_f" > "$ROOT/at.sc" 2>&1; then
            pass "shellcheck -s sh tests/$_at_base"
        else
            fail "shellcheck -s sh tests/$_at_base: $(head -n 5 "$ROOT/at.sc" | tr '\n' ' ')"
        fi
    done
else
    printf 'note: shellcheck not installed; skipping shellcheck audit\n'
fi

# ---------------------------------------------------------------------------
# 3. workflow audit: actionlint (when available), Alpine BusyBox ash, no bashisms
# ---------------------------------------------------------------------------
printf '\n--- workflow audit ---\n'
_act_bin=""
if [ -n "${ACTIONLINT_BIN:-}" ] && [ -x "${ACTIONLINT_BIN:-}" ]; then
    _act_bin=$ACTIONLINT_BIN
elif command -v actionlint >/dev/null 2>&1; then
    _act_bin=$(command -v actionlint)
fi
if [ -n "$_act_bin" ]; then
    if (cd "$REPO_DIR" && "$_act_bin" -color=false .github/workflows/*.yml) \
        > "$ROOT/at.actionlint" 2>&1; then
        pass "actionlint reports no workflow errors"
    else
        fail "actionlint reports workflow errors: $(head -n 5 "$ROOT/at.actionlint" | tr '\n' ' ')"
    fi
else
    printf 'note: actionlint not available; skipping actionlint invocation\n'
fi

if [ -f "$REPO_DIR/.github/workflows/build-psiphon.yml" ]; then
    if grep -F -q "alpine:3.20" "$REPO_DIR/.github/workflows/build-psiphon.yml" && \
       grep -F -q "ash tests/run-all.sh" "$REPO_DIR/.github/workflows/build-psiphon.yml"; then
        pass "workflow runs tests/run-all.sh under Alpine BusyBox ash"
    else
        fail "workflow runs tests/run-all.sh under Alpine BusyBox ash"
    fi
else
    fail "workflow file .github/workflows/build-psiphon.yml exists"
fi

# ---------------------------------------------------------------------------
# 4. Forbidden constructs across production/install/tests/workflow
# ---------------------------------------------------------------------------
audit_paths() {
    _ap_desc=$1
    _ap_pat=$2
    shift 2
    _ap_hits=""
    for _ap_rel in "$@"; do
        [ -f "$REPO_DIR/$_ap_rel" ] || continue
        awk '!/^[[:space:]]*#/ { print FNR ":" $0 }' "$REPO_DIR/$_ap_rel" \
            > "$ROOT/at.code"
        if grep -E -e "$_ap_pat" "$ROOT/at.code" > "$ROOT/at.hits" 2>/dev/null; then
            while IFS= read -r _ap_hit || [ -n "$_ap_hit" ]; do
                _ap_hits="$_ap_hits $_ap_rel:$_ap_hit"
            done < "$ROOT/at.hits"
        fi
    done
    if [ -z "$_ap_hits" ]; then
        pass "$_ap_desc"
    else
        fail "$_ap_desc ($_ap_hits)"
    fi
}

printf '\n--- forbidden bashisms and non-POSIX tools (production + install.sh) ---\n'
audit_paths "production: no bash [[ ]]" \
    '(^|[[:space:];|&])\[\[([[:space:]]|\$)|[[:space:]]\]\]([[:space:];|&)]|$)' $PROD_FILES
audit_paths "production: no local keyword" \
    '(^|[^A-Za-z0-9_])local[[:space:]]+[A-Za-z_]' $PROD_FILES
audit_paths "production: no process substitution" '[<>]\(' $PROD_FILES
audit_paths "production: no bash array assignments" \
    '[A-Za-z_][A-Za-z0-9_]*=\(' $PROD_FILES
audit_paths "production: no function keyword" \
    '(^|[^A-Za-z0-9_])function[[:space:]]+[A-Za-z_][A-Za-z0-9_]*([[:space:]]*\(\))?[[:space:]]*\{' $PROD_FILES
audit_paths "production: no jq usage" '(^|[^A-Za-z0-9_])jq([^A-Za-z0-9_]|$)' $PROD_FILES
audit_paths "production: no flock usage" '(^|[^A-Za-z0-9_])flock([^A-Za-z0-9_]|$)' $PROD_FILES
audit_paths "production: no date -d" 'date[[:space:]]+-d([^A-Za-z]|$)' $PROD_FILES
audit_paths "production: no sed -i" 'sed[[:space:]]+-i([^A-Za-z]|$)' $PROD_FILES
audit_paths "production: no GNU-only grep flags (-P/-r/-R/-o)" \
    'grep[[:space:]]+-[A-Za-z]*[PrRo]' $PROD_FILES
audit_paths "production: no /bin/bash" '/bin/bash' $PROD_FILES

printf '\n--- forbidden tools in tests (non-audit suites) ---\n'
audit_paths "tests: no /bin/bash" '/bin/bash' $REL_TESTS
audit_paths "tests: no jq usage" '(^|[^A-Za-z0-9_])jq([^A-Za-z0-9_]|$)' $REL_TESTS
audit_paths "tests: no flock usage" '(^|[^A-Za-z0-9_])flock([^A-Za-z0-9_]|$)' $REL_TESTS
audit_paths "tests: no date -d" 'date[[:space:]]+-d([^A-Za-z]|$)' $REL_TESTS
audit_paths "tests: no sed -i" 'sed[[:space:]]+-i([^A-Za-z]|$)' $REL_TESTS
audit_paths "tests: no GNU-only grep flags (-P/-r/-R/-o)" \
    'grep[[:space:]]+-[A-Za-z]*[PrRo]' $REL_TESTS

p3_audit_no_private_base() {
    _anpb_hits=""
    for _anpb_f in "$TESTS_DIR"/*.sh; do
        _anpb_base=$(basename "$_anpb_f")
        [ "$_anpb_base" = "test_p3_audit.sh" ] && continue
        if grep -F -e "$1" "$_anpb_f" > "$ROOT/at.hits" 2>/dev/null; then
            while IFS= read -r _anpb_hit || [ -n "$_anpb_hit" ]; do
                _anpb_hits="$_anpb_hits tests/$_anpb_base:$_anpb_hit"
            done < "$ROOT/at.hits"
        fi
    done
    if [ -z "$_anpb_hits" ]; then
        pass "$2"
    else
        fail "$2 ($_anpb_hits)"
    fi
}
p3_audit_no_private_base "$(printf '/private/%s' var)" \
    "tests: no hardcoded /private/var test base"
p3_audit_no_private_base "/bin/dash" \
    "tests: do not hardcode a /bin/dash runtime dependency"

printf '\n--- forbidden bashisms and tools in workflow shell blocks ---\n'
audit_paths "workflow: no bash [[ ]]" \
    '(^|[[:space:];|&])\[\[([[:space:]]|\$)|[[:space:]]\]\]([[:space:];|&)]|$)' $WORKFLOW_FILES
audit_paths "workflow: no local keyword" \
    '(^|[^A-Za-z0-9_])local[[:space:]]+[A-Za-z_]' $WORKFLOW_FILES
audit_paths "workflow: no process substitution" '[<>]\(' $WORKFLOW_FILES
audit_paths "workflow: no bash array assignments" \
    '[A-Za-z_][A-Za-z0-9_]*=\(' $WORKFLOW_FILES
audit_paths "workflow: no function keyword" \
    '(^|[^A-Za-z0-9_])function[[:space:]]+[A-Za-z_][A-Za-z0-9_]*([[:space:]]*\(\))?[[:space:]]*\{' $WORKFLOW_FILES
audit_paths "workflow: no jq usage" '(^|[^A-Za-z0-9_])jq([^A-Za-z0-9_]|$)' $WORKFLOW_FILES
audit_paths "workflow: no flock usage" '(^|[^A-Za-z0-9_])flock([^A-Za-z0-9_]|$)' $WORKFLOW_FILES
audit_paths "workflow: no date -d" 'date[[:space:]]+-d([^A-Za-z]|$)' $WORKFLOW_FILES
audit_paths "workflow: no sed -i" 'sed[[:space:]]+-i([^A-Za-z]|$)' $WORKFLOW_FILES
audit_paths "workflow: no GNU-only grep flags (-P/-r/-R/-o)" \
    'grep[[:space:]]+-[A-Za-z]*[PrRo]' $WORKFLOW_FILES
audit_paths "workflow: no /bin/bash or bash shell override" \
    '/bin/bash|shell:[[:space:]]*bash' $WORKFLOW_FILES

# ---------------------------------------------------------------------------
# 5. /proc cmdline reads use tr '\0' ' ' pipeline, never command substitution
# ---------------------------------------------------------------------------
printf '\n--- /proc cmdline pipeline audit ---\n'
_at_cmd_bad=0
_at_cmd_total=0
for _at_f in $PROD_FILES; do
    [ -f "$REPO_DIR/$_at_f" ] || continue
    awk '!/^[[:space:]]*#/ && /\/proc\// && /cmdline/ { print FNR ":" $0 }' \
        "$REPO_DIR/$_at_f" > "$ROOT/at.cmdline"
    _at_file_lines=0
    _at_file_pipe=0
    while IFS= read -r _line || [ -n "$_line" ]; do
        _at_file_lines=$((_at_file_lines + 1))
        _at_cmd_total=$((_at_cmd_total + 1))
        if printf '%s\n' "$_line" | grep -F -e '$(' -e '`' >/dev/null 2>&1; then
            fail "cmdline read uses command substitution: $_at_f:$_line"
            _at_cmd_bad=1
            continue
        fi
        case "$_line" in
            *"tr '\\0' ' ' < \"/proc/"*"| grep -F"*)
                _at_file_pipe=1
                ;;
            *"tr '\\0' '\\n' < \"/proc/"*"| awk"*)
                _at_file_pipe=1
                ;;
        esac
    done < "$ROOT/at.cmdline"
    if [ "$_at_file_lines" -gt 0 ] && [ "$_at_file_pipe" -eq 0 ]; then
        fail "$_at_f has cmdline reads without tr pipeline"
        _at_cmd_bad=1
    fi
done
if [ "$_at_cmd_bad" = 0 ] && [ "$_at_cmd_total" -ge 6 ]; then
    pass "all prod/install cmdline reads use tr pipeline without command substitution"
else
    fail "cmdline audit failed or too few sites (total=$_at_cmd_total)"
fi

# ---------------------------------------------------------------------------
# 6. daemon sleep N & wait $! in supervisor/watchdog/core
# ---------------------------------------------------------------------------
printf '\n--- daemon sleep & wait audit ---\n'
for _at_f in sbin/psiphon-supervisor sbin/psiphon-watchdog sbin/psiphon-watchdogd; do
    awk '!/^[[:space:]]*#/ && /(^|[^A-Za-z_])sleep[[:space:]]/ && $0 !~ /&/ { print FNR ":" $0 }' \
        "$REPO_DIR/$_at_f" > "$ROOT/at.sleep.bad"
    if [ -s "$ROOT/at.sleep.bad" ]; then
        fail "$_at_f has foreground sleep without & ($(head -n 3 "$ROOT/at.sleep.bad" | tr '\n' ' '))"
    else
        pass "$_at_f uses only background sleep ... &"
    fi
    if grep -E 'wait[[:space:]]+"?\$' "$REPO_DIR/$_at_f" >/dev/null 2>&1; then
        pass "$_at_f waits using wait with PID variable"
    else
        fail "$_at_f does not wait using wait with PID variable"
    fi
done

finish_tests
