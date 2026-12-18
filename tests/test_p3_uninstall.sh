#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2012  # ls -A portable directory listing for assertions
# Coverage (Phase 3): psiphon uninstall — no-tty refusal without --yes,
# unknown arg rc2, --yes full removal (links/lib/runtime/generated config/
# settings/data) with service stop, --keep-config keeps only settings.conf and
# datastore, tolerant of already-missing paths, invoked via CLI copy outside
# removed tree.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

grep_i() {
    grep -i -E -q -e "$1" 2>/dev/null
}

assert_nodes_unchanged() {
    _anu_desc=$1
    assert_files_equal "$_anu_desc: settings bytes unchanged" \
        "$ROOT/settings.expected" "$P3_SETTINGS"
    assert_files_equal "$_anu_desc: datastore sentinel unchanged" \
        "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
    assert_file_exists "$_anu_desc: generated config still present" "$P3_CONFIG"
    assert_eq "$_anu_desc: supervisor PID unchanged" "$_old_sup" \
        "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
    assert_eq "$_anu_desc: client PID unchanged" "$_old_cli" \
        "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
    assert_service_running "$_anu_desc service"
}

assert_pid_gone_now() {
    _apgn_desc=$1
    _apgn_pid=$2
    if [ -z "$_apgn_pid" ]; then
        pass "$_apgn_desc (no PID recorded)"
        return 0
    fi
    if wait_pid_gone "$_apgn_pid" 80; then
        pass "$_apgn_desc"
    else
        fail "$_apgn_desc (PID $_apgn_pid still alive)"
    fi
}

assert_no_symlinks_under_prefix() {
    _ans_desc=$1
    _ans_links=""
    if [ -d "$P3_PREFIX" ]; then
        _ans_links=$(find "$P3_PREFIX" -type l 2>/dev/null | sort | tr '\n' ' ')
    fi
    assert_eq "$_ans_desc: no leftover symlinks under prefix" "" "$_ans_links"
}

prepare_uninstall_root() {
    p3_root_new
    p3_make_release 0.1.0 working
    p3_set_latest 0.1.0
    p3_clear_mock_logs
    p3_run_install --version 0.1.0
    if [ "$WD_RC" -ne 0 ]; then
        echo "prepare_uninstall_root: install failed rc=$WD_RC" >&2
        exit 1
    fi
    kv_set "$P3_SETTINGS" EGRESS_REGION '"DE"'
    printf '# uninstall settings sentinel\n' >> "$P3_SETTINGS"
    chmod 600 "$P3_SETTINGS"
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    printf 'datastore-sentinel-uninstall\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
    p3_prepare_cli_copy || exit 1
}

# ---------------------------------------------------------------------------
# 1. No tty without --yes refuses without changes; unknown args rc2
# ---------------------------------------------------------------------------
printf '\n--- uninstall without --yes and no tty refuses ---\n'
prepare_uninstall_root
assert_service_running "pre-uninstall"
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
_old_wd=$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")
if [ -n "$_old_wd" ] && test_pid_alive "$_old_wd"; then
    pass "pre-uninstall: watchdogd alive (PID $_old_wd)"
else
    fail "pre-uninstall: watchdogd alive (PID [$_old_wd])"
fi
assert_file_exists "pre-uninstall: generated config exists" "$P3_CONFIG"

p3_clear_mock_logs
p3_run_cli_no_tty uninstall
assert_rc "uninstall without --yes and no tty exits 1" 1 "$WD_RC"
_comb=$(combined_output)
if printf '%s\n' "$_comb" | grep_i 'tty|terminal|yes'; then
    pass "uninstall no-tty refusal prints clear message"
else
    fail "uninstall no-tty refusal prints clear message"
fi
p3_assert_current_version "after no-tty refusal" 0.1.0
p3_assert_active_layout "after no-tty refusal" 0.1.0
p3_assert_installed_links "after no-tty refusal" 0.1.0
assert_nodes_unchanged "after no-tty refusal"
assert_eq "no-tty refusal made no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"

# Unknown argument rc 2 leaves everything unchanged.
p3_run_cli uninstall --yes --bogus
assert_rc "uninstall unknown argument exits 2" 2 "$WD_RC"
assert_nodes_unchanged "after unknown-arg refusal"
assert_file_exists "unknown arg left CLI copy" "$ROOT/cli-copy"

# ---------------------------------------------------------------------------
# 2. uninstall --yes removes links/lib/runtime/config/data and stops service
# ---------------------------------------------------------------------------
printf '\n--- uninstall --yes full removal ---\n'
p3_run_cli uninstall --yes
assert_rc "uninstall --yes exits 0" 0 "$WD_RC"
_comb=$(combined_output)
if printf '%s\n' "$_comb" | grep_i 'psiphon|uninstall|removed'; then
    pass "uninstall --yes prints clear summary"
else
    fail "uninstall --yes prints clear summary"
fi
assert_pid_gone_now "uninstall --yes stopped supervisor" "$_old_sup"
assert_pid_gone_now "uninstall --yes stopped client" "$_old_cli"
assert_pid_gone_now "uninstall --yes stopped watchdogd" "$_old_wd"
assert_path_gone "uninstall --yes removed bin/psiphon link" "$P3_PREFIX/bin/psiphon"
assert_path_gone "uninstall --yes removed psiphon-run link" "$P3_PREFIX/sbin/psiphon-run"
assert_path_gone "uninstall --yes removed psiphon-supervisor link" "$P3_PREFIX/sbin/psiphon-supervisor"
assert_path_gone "uninstall --yes removed psiphon-watchdog link" "$P3_PREFIX/sbin/psiphon-watchdog"
assert_path_gone "uninstall --yes removed psiphon-watchdogd link" "$P3_PREFIX/sbin/psiphon-watchdogd"
assert_path_gone "uninstall --yes removed psiphon-tunnel-core link" "$P3_PREFIX/sbin/psiphon-tunnel-core"
assert_path_gone "uninstall --yes removed init link" "$P3_INIT"
assert_path_gone "uninstall --yes removed template link" "$P3_TEMPLATE"
assert_path_gone "uninstall --yes removed lib dir" "$P3_LIB_DIR"
assert_path_gone "uninstall --yes removed runtime dir" "$ROOT/tmp/psiphon"
assert_path_gone "uninstall --yes removed generated config" "$P3_CONFIG"
assert_path_gone "uninstall --yes removed etc/psiphon dir" "$P3_PREFIX/etc/psiphon"
assert_path_gone "uninstall --yes removed var/lib/psiphon dir" "$P3_PREFIX/var/lib/psiphon"
assert_no_symlinks_under_prefix "uninstall --yes"
p3_assert_no_temp_leftovers "uninstall --yes"
assert_file_exists "uninstall --yes left CLI test copy outside tree" "$ROOT/cli-copy"

# ---------------------------------------------------------------------------
# 3. uninstall --yes --keep-config keeps only settings.conf + datastore, then
#    a second run tolerates already-missing paths and removes kept files
# ---------------------------------------------------------------------------
printf '\n--- uninstall --yes --keep-config ---\n'
prepare_uninstall_root
assert_service_running "pre-keep-config"
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
_old_wd=$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")
assert_file_exists "pre-keep-config: generated config exists" "$P3_CONFIG"

p3_run_cli uninstall --yes --keep-config
assert_rc "uninstall --yes --keep-config exits 0" 0 "$WD_RC"
assert_pid_gone_now "keep-config stopped supervisor" "$_old_sup"
assert_pid_gone_now "keep-config stopped client" "$_old_cli"
assert_pid_gone_now "keep-config stopped watchdogd" "$_old_wd"
assert_path_gone "keep-config removed bin/psiphon link" "$P3_PREFIX/bin/psiphon"
assert_path_gone "keep-config removed psiphon-run link" "$P3_PREFIX/sbin/psiphon-run"
assert_path_gone "keep-config removed psiphon-supervisor link" "$P3_PREFIX/sbin/psiphon-supervisor"
assert_path_gone "keep-config removed psiphon-watchdog link" "$P3_PREFIX/sbin/psiphon-watchdog"
assert_path_gone "keep-config removed psiphon-watchdogd link" "$P3_PREFIX/sbin/psiphon-watchdogd"
assert_path_gone "keep-config removed psiphon-tunnel-core link" "$P3_PREFIX/sbin/psiphon-tunnel-core"
assert_path_gone "keep-config removed init link" "$P3_INIT"
assert_path_gone "keep-config removed template link" "$P3_TEMPLATE"
assert_path_gone "keep-config removed lib dir" "$P3_LIB_DIR"
assert_path_gone "keep-config removed runtime dir" "$ROOT/tmp/psiphon"
assert_path_gone "keep-config removed generated config" "$P3_CONFIG"
assert_file_exists "keep-config keeps settings.conf" "$P3_SETTINGS"
assert_files_equal "keep-config preserves settings bytes" \
    "$ROOT/settings.expected" "$P3_SETTINGS"
assert_file_mode "keep-config settings.conf mode 600" "$P3_SETTINGS" "-rw-------"
assert_file_exists "keep-config keeps datastore dir" "$P3_DATA_DIR"
assert_files_equal "keep-config preserves datastore sentinel" \
    "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
assert_file_mode "keep-config data dir mode 700" "$P3_DATA_DIR" "drwx------"
assert_eq "keep-config leaves only settings.conf in etc/psiphon" "settings.conf " \
    "$(ls -A "$P3_PREFIX/etc/psiphon" 2>/dev/null | sort | tr '\n' ' ')"
assert_eq "keep-config leaves only data dir in var/lib/psiphon" "data " \
    "$(ls -A "$P3_PREFIX/var/lib/psiphon" 2>/dev/null | sort | tr '\n' ' ')"
assert_eq "keep-config leaves only sentinel in datastore" "sentinel.txt " \
    "$(ls -A "$P3_DATA_DIR" 2>/dev/null | sort | tr '\n' ' ')"
assert_no_symlinks_under_prefix "keep-config"
p3_assert_no_temp_leftovers "keep-config"

printf '\n--- uninstall tolerates already-missing paths ---\n'
p3_run_cli uninstall --yes
assert_rc "second uninstall with links/lib/runtime/config missing exits 0" 0 "$WD_RC"
assert_path_gone "second uninstall removed kept settings.conf dir" "$P3_PREFIX/etc/psiphon"
assert_path_gone "second uninstall removed kept var/lib/psiphon dir" "$P3_PREFIX/var/lib/psiphon"
assert_no_symlinks_under_prefix "second uninstall"

finish_tests
