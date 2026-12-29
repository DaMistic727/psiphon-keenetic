#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# shellcheck disable=SC2086  # PROD_FILES is a fixed whitespace-separated list
# shellcheck disable=SC2016  # literal $()/variable strings in grep/awk checks
# Coverage: POSIX/BusyBox static audit of production scripts and tests:
# dash -n, shellcheck -s sh, forbidden bashisms/GNU tools, /proc cmdline
# pipeline usage, sleep & wait pattern, data-only settings (no source).

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

PROD_FILES="install.sh uninstall.sh bin/psiphon etc/init.d/S99psiphon sbin/psiphon-run sbin/psiphon-supervisor sbin/psiphon-watchdog sbin/psiphon-watchdogd sbin/psiphon-check-youtube sbin/psiphon-check-gemini sbin/psiphon-check-custom sbin/psiphon-ndm lib/ui.sh lib/i18n.sh lib/countries.sh lib/tui.sh lib/report.sh lib/speedtest.sh lib/notices.sh lib/proc.sh lib/health.sh tools/sync-ui.sh tools/sync-proc.sh tools/sync-health.sh"

SYNTAX_SH="$TEST_SHELL_BIN"
pass "syntax check shell available ($SYNTAX_SH)"

# ---------------------------------------------------------------------------
# POSIX shell -n syntax checks on production scripts and tests/fixtures
# ---------------------------------------------------------------------------
printf '\n--- shell -n syntax checks ($SYNTAX_SH) ---\n'
create_root
for _f in $PROD_FILES; do
    if [ ! -f "$REPO_DIR/$_f" ]; then
        fail "$SYNTAX_SH -n $_f (missing file)"
        continue
    fi
    if "$SYNTAX_SH" -n "$REPO_DIR/$_f" > "$ROOT/syntax.out" 2>&1; then
        pass "$SYNTAX_SH -n $_f"
    else
        fail "$SYNTAX_SH -n $_f: $(head -n 3 "$ROOT/syntax.out" | tr '\n' ' ')"
    fi
done
for _f in "$TESTS_DIR"/*.sh; do
    _base=$(basename "$_f")
    if "$SYNTAX_SH" -n "$_f" > "$ROOT/syntax.out" 2>&1; then
        pass "$SYNTAX_SH -n tests/$_base"
    else
        fail "$SYNTAX_SH -n tests/$_base: $(head -n 3 "$ROOT/syntax.out" | tr '\n' ' ')"
    fi
done

# ---------------------------------------------------------------------------
# Run shellcheck -s sh on production scripts and tests/fixtures
# ---------------------------------------------------------------------------
printf '\n--- shellcheck -s sh ---\n'
if command -v shellcheck >/dev/null 2>&1; then
    for _f in $PROD_FILES; do
        if shellcheck -s sh "$REPO_DIR/$_f" > "$ROOT/sc.out" 2>&1; then
            pass "shellcheck -s sh $_f"
        else
            fail "shellcheck -s sh $_f: $(head -n 5 "$ROOT/sc.out" | tr '\n' ' ')"
        fi
    done
    for _f in "$TESTS_DIR"/*.sh; do
        _base=$(basename "$_f")
        if shellcheck -s sh "$_f" > "$ROOT/sc.out" 2>&1; then
            pass "shellcheck -s sh tests/$_base"
        else
            fail "shellcheck -s sh tests/$_base: $(head -n 5 "$ROOT/sc.out" | tr '\n' ' ')"
        fi
    done
else
    echo "note: shellcheck not installed; skipping shellcheck checks"
fi

# ---------------------------------------------------------------------------
# Forbidden bashisms / non-POSIX tools in production scripts (comments excluded)
# ---------------------------------------------------------------------------
audit_no_match() {
    _anm_desc=$1
    _anm_pat=$2
    shift 2
    _anm_hits=""
    for _anm_f in "$@"; do
        awk '!/^[[:space:]]*#/ { print FNR ":" $0 }' "$REPO_DIR/$_anm_f" \
            > "$ROOT/audit.code"
        if grep -E -e "$_anm_pat" "$ROOT/audit.code" > "$ROOT/audit.hits" 2>/dev/null; then
            while IFS= read -r _anm_hit || [ -n "$_anm_hit" ]; do
                _anm_hits="$_anm_hits $_anm_f:$_anm_hit"
            done < "$ROOT/audit.hits"
        fi
    done
    if [ -z "$_anm_hits" ]; then
        pass "$_anm_desc"
    else
        fail "$_anm_desc ($_anm_hits)"
    fi
}

printf '\n--- POSIX/BusyBox forbidden constructs (production) ---\n'
audit_no_match "no bash [[ ]] tests" \
    '(^|[[:space:];|&])\[\[([[:space:]]|\$)|[[:space:]]\]\]([[:space:];|&)]|$)' $PROD_FILES
audit_no_match "no POSIX-incompatible local keyword" \
    '(^|[^A-Za-z0-9_])local[[:space:]]+[A-Za-z_]' $PROD_FILES
audit_no_match "no process substitution" '[<>]\(' $PROD_FILES
audit_no_match "no bash array assignments" \
    '[A-Za-z_][A-Za-z0-9_]*=\(' $PROD_FILES
audit_no_match "no 'function name' bashism" \
    '(^|[^A-Za-z0-9_])function[[:space:]]+[A-Za-z_][A-Za-z0-9_]*([[:space:]]*\(\))?[[:space:]]*\{' $PROD_FILES
audit_no_match "no jq usage" '(^|[^A-Za-z0-9_])jq([^A-Za-z0-9_]|$)' $PROD_FILES
audit_no_match "no flock usage" '(^|[^A-Za-z0-9_])flock([^A-Za-z0-9_]|$)' $PROD_FILES
audit_no_match "no date -d" 'date[[:space:]]+-d([^A-Za-z]|$)' $PROD_FILES
audit_no_match "no sed -i" 'sed[[:space:]]+-i([^A-Za-z]|$)' $PROD_FILES
audit_no_match "no GNU-only grep flags (-P/-r/-R/-o)" \
    'grep[[:space:]]+-[A-Za-z]*[PrRo]' $PROD_FILES
audit_no_match "no GNU-only od flags (-A/-t/-j/-N)" \
    '(^|[^A-Za-z0-9_])od[[:space:]]+-[A-Za-z]*[AtjN]' $PROD_FILES
audit_no_match "settings files are never sourced" \
    '^[[:space:]]*(source[[:space:]]|\.[[:space:]])[^)]*SETTINGS' $PROD_FILES
# The pattern above is narrow; also assert there is no bare dot-command anywhere.
# Only bin/psiphon may source the trusted local UI modules; settings and all
# other dot-command sources remain forbidden.
_dot_bad=""
for _f in $PROD_FILES; do
    awk '!/^[[:space:]]*#/ && /^[[:space:]]*\.[[:space:]]/ { print FNR ":" $0 }' \
        "$REPO_DIR/$_f" > "$ROOT/audit.dot"
    while IFS= read -r _dot_line || [ -n "$_dot_line" ]; do
        case "$_f:$_dot_line" in
            bin/psiphon:*'. "$CLI_LIB_DIR/'*) ;;
            sbin/psiphon-watchdog:*'. "$WD_LIB_DIR/notices.sh"'*) ;;
            *) _dot_bad="$_dot_bad $_f:$_dot_line" ;;
        esac
    done < "$ROOT/audit.dot"
done
if [ -z "$_dot_bad" ]; then
    pass "only trusted UI modules are sourced (no other dot-command sources)"
else
    fail "unexpected dot-command source ($_dot_bad)"
fi
audit_no_match "no eval of settings" \
    '(^|[^A-Za-z0-9_])eval[[:space:]]' $PROD_FILES

# ---------------------------------------------------------------------------
# /proc/<pid>/cmdline must be read via tr '\0' ' ' pipeline (not $()/backticks)
# ---------------------------------------------------------------------------
printf '\n--- /proc cmdline pipeline audit ---\n'
_cmdline_bad=0
_cmdline_total=0
for _f in $PROD_FILES; do
    awk '!/^[[:space:]]*#/ && /\/proc\// && /cmdline/ { print FNR ":" $0 }' \
        "$REPO_DIR/$_f" > "$ROOT/cmdline.lines"
    while IFS= read -r _line || [ -n "$_line" ]; do
        _cmdline_total=$((_cmdline_total + 1))
        if printf '%s\n' "$_line" | grep -F -e '$(' -e '`' >/dev/null 2>&1; then
            fail "cmdline is not read via command substitution: $_f:$_line"
            _cmdline_bad=1
            continue
        fi
        case "$_line" in
            *"[ -r \"/proc/"*"/cmdline\" ]"*)
                ;;
            *"tr '\\0' ' ' < \"/proc/"*"/cmdline\""*"| grep -F"*)
                ;;
            *"tr '\\0' '\\n' < \"/proc/"*"/cmdline\""*"| awk"*)
                ;;
            *)
                fail "unexpected /proc cmdline handling: $_f:$_line"
                _cmdline_bad=1
                ;;
        esac
    done < "$ROOT/cmdline.lines"
done
if [ "$_cmdline_bad" = 0 ] && [ "$_cmdline_total" -ge 6 ]; then
    pass "all cmdline reads use tr '\\0' ' ' pipeline (not command substitution)"
else
    fail "cmdline audit failed or found too few cmdline sites (total=$_cmdline_total)"
fi

# ---------------------------------------------------------------------------
# sleep N & wait $! in supervisor/watchdog/watchdogd
# ---------------------------------------------------------------------------
printf '\n--- sleep N & wait pattern audit ---\n'
for _f in sbin/psiphon-supervisor sbin/psiphon-watchdog sbin/psiphon-watchdogd; do
    awk '!/^[[:space:]]*#/ && /(^|[^A-Za-z_])sleep[[:space:]]/ && $0 !~ /&/ { print FNR ":" $0 }' \
        "$REPO_DIR/$_f" > "$ROOT/sleep.bad"
    if [ -s "$ROOT/sleep.bad" ]; then
        fail "$_f has foreground sleep without & ($(head -n 3 "$ROOT/sleep.bad" | tr '\n' ' '))"
    else
        pass "$_f uses only background sleep ... &"
    fi
    awk '!/^[[:space:]]*#/ && /(^|[^A-Za-z_])sleep[[:space:]]/ { n++ } END { print n + 0 }' \
        "$REPO_DIR/$_f" > "$ROOT/sleep.count"
    _sc=$(cat "$ROOT/sleep.count")
    if [ "$_sc" -ge 1 ]; then
        pass "$_f contains sleep calls paired with wait"
    else
        fail "$_f has no sleep calls"
    fi
    if grep -E 'wait[[:space:]]+"?\$' "$REPO_DIR/$_f" >/dev/null 2>&1; then
        pass "$_f waits using wait with PID variable"
    else
        fail "$_f does not wait using wait with PID variable"
    fi
done

# ---------------------------------------------------------------------------
# In-place log rotation: rotation function must use tail -c + truncate, not mv/chmod
# ---------------------------------------------------------------------------
printf '\n--- in-place log rotation static check ---\n'
if awk '/^rotate_one_log\(\)/,/^}/' "$REPO_DIR/sbin/psiphon-watchdog" > "$ROOT/rot.fn" && \
   grep -F 'tail -c' "$ROOT/rot.fn" >/dev/null 2>&1 && \
   grep -F ': > "$_ro_file"' "$ROOT/rot.fn" >/dev/null 2>&1 && \
   ! grep -E '(^|[^A-Za-z_])mv([[:space:]]|$)|chmod' "$ROOT/rot.fn" >/dev/null 2>&1; then
    pass "rotate_one_log copies tail and truncates in place without mv/chmod"
else
    fail "rotate_one_log must copy tail and truncate in place without mv/chmod"
fi

# ---------------------------------------------------------------------------
# Process-identity & argv matcher synchronization across all 7 entrypoints (A-76)
# ---------------------------------------------------------------------------
printf '\n--- sync-proc.sh & proc helper equality audit ---\n'
if "$TEST_SHELL_BIN" "$REPO_DIR/tools/sync-proc.sh" --check > "$ROOT/sync-proc.out" 2>&1; then
    pass "tools/sync-proc.sh --check passes across all 7 entrypoints"
else
    fail "tools/sync-proc.sh --check failed: $(head -n 3 "$ROOT/sync-proc.out" | tr '\n' ' ')"
fi
if "$TEST_SHELL_BIN" "$REPO_DIR/tools/sync-health.sh" --check > "$ROOT/sync-health.out" 2>&1; then
    pass "tools/sync-health.sh --check passes across install.sh and bin/psiphon"
else
    fail "tools/sync-health.sh --check failed: $(head -n 3 "$ROOT/sync-health.out" | tr '\n' ' ')"
fi
for _fn in proc_identity cmd_matches_name; do
    awk "/^${_fn}\(\) \{/,/^\}/" "$REPO_DIR/lib/proc.sh" > "$ROOT/ref_${_fn}.sh"
    _eq_bad=""
    for _pf in bin/psiphon etc/init.d/S99psiphon install.sh sbin/psiphon-supervisor sbin/psiphon-watchdog sbin/psiphon-watchdogd uninstall.sh; do
        awk "/^${_fn}\(\) \{/,/^\}/" "$REPO_DIR/$_pf" > "$ROOT/got_${_fn}.sh"
        if ! cmp -s "$ROOT/ref_${_fn}.sh" "$ROOT/got_${_fn}.sh"; then
            _eq_bad="$_eq_bad $_pf"
        fi
    done
    if [ -z "$_eq_bad" ]; then
        pass "$_fn matches canonical lib/proc.sh identically across all 7 entrypoints"
    else
        fail "$_fn diverged from lib/proc.sh in:$_eq_bad"
    fi
done

finish_tests
