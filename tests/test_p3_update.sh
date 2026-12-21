#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (Phase 3): psiphon update lifecycle — install.sh SHA verification
# (tampered asset aborts without installer), v0.1.0 -> v0.2.0 update preserves
# settings bytes + datastore, replaces running service, removes old version
# dir; already up to date without --force does not download installer;
# broken new binary rolls back pointer/links/service/settings/data; update
# usage errors rc2; update-mode config flags rejected rc2; same-version
# --force success and broken same-version --force rollback restores old dir.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

grep_i() {
    grep -i -E -q -e "$1" 2>/dev/null
}

only_active_entries() {
    _oae_expected=$2
    if [ -n "${3:-}" ]; then
        _oae_expected="$2 $3 current "
    else
        _oae_expected="$2 current "
    fi
    assert_eq "$1: expected version dirs remain" "$_oae_expected" \
        "$(p3_lib_entries)"
}

assert_service_pids_changed() {
    _aspc_desc=$1
    _aspc_oldsup=$2
    _aspc_oldcli=$3
    _aspc_newsup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _aspc_newcli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    assert_ne "$_aspc_desc: new supervisor PID differs" "$_aspc_oldsup" "$_aspc_newsup"
    assert_ne "$_aspc_desc: new client PID differs" "$_aspc_oldcli" "$_aspc_newcli"
    if wait_pid_gone "$_aspc_oldsup" 50; then
        pass "$_aspc_desc: old supervisor stopped"
    else
        fail "$_aspc_desc: old supervisor stopped (PID $_aspc_oldsup)"
    fi
    if wait_pid_gone "$_aspc_oldcli" 50; then
        pass "$_aspc_desc: old client stopped"
    else
        fail "$_aspc_desc: old client stopped (PID $_aspc_oldcli)"
    fi
}

assert_rollback_state() {
    _arbs_desc=$1
    _arbs_ver=$2
    _arbs_oldsup=$3
    _arbs_oldcli=$4
    assert_rc "$_arbs_desc: update exits nonzero" 1 "$WD_RC"
    _arbs_comb=$(combined_output)
    assert_contains "$_arbs_desc: output mentions rollback to old version" \
        "$_arbs_comb" "rolled back to ${_arbs_ver}"
    p3_assert_current_version "$_arbs_desc" "$_arbs_ver"
    p3_assert_installed_links "$_arbs_desc" "$_arbs_ver"
    p3_assert_active_layout "$_arbs_desc" "$_arbs_ver"
    only_active_entries "$_arbs_desc" 0.1.0 "$_arbs_ver"
    assert_files_equal "$_arbs_desc: settings bytes preserved" \
        "$ROOT/settings.expected" "$P3_SETTINGS"
    assert_files_equal "$_arbs_desc: datastore sentinel preserved" \
        "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
    assert_service_running "$_arbs_desc service"
    assert_service_pids_changed "$_arbs_desc" "$_arbs_oldsup" "$_arbs_oldcli"
    p3_assert_no_temp_leftovers "$_arbs_desc"
}

assert_update_usage_error() {
    _aue_desc=$1
    shift
    _aue_cur=$(cat "$P3_CURRENT_FILE" 2>/dev/null || true)
    _aue_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _aue_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    p3_clear_mock_logs
    p3_run_cli update "$@"
    assert_rc "$_aue_desc: rc 2" 2 "$WD_RC"
    assert_eq "$_aue_desc: current version unchanged" "$_aue_cur" \
        "$(cat "$P3_CURRENT_FILE" 2>/dev/null || true)"
    assert_eq "$_aue_desc: supervisor PID unchanged" "$_aue_sup" \
        "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
    assert_eq "$_aue_desc: client PID unchanged" "$_aue_cli" \
        "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
    assert_eq "$_aue_desc: no curl calls" "0" \
        "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
}

assert_update_flag_rejected() {
    _aufr_desc=$1
    shift
    _aufr_cur=$(cat "$P3_CURRENT_FILE" 2>/dev/null || true)
    _aufr_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _aufr_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    p3_clear_mock_logs
    p3_run_install --update --version 0.2.0 "$@"
    assert_rc "$_aufr_desc: rc 2" 2 "$WD_RC"
    assert_eq "$_aufr_desc: current version unchanged" "$_aufr_cur" \
        "$(cat "$P3_CURRENT_FILE" 2>/dev/null || true)"
    assert_eq "$_aufr_desc: supervisor PID unchanged" "$_aufr_sup" \
        "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
    assert_eq "$_aufr_desc: client PID unchanged" "$_aufr_cli" \
        "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
    assert_files_equal "$_aufr_desc: settings bytes unchanged" \
        "$ROOT/settings.expected" "$P3_SETTINGS"
    assert_eq "$_aufr_desc: no curl calls" "0" \
        "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
}

# ---------------------------------------------------------------------------
# Setup: fresh working v0.1.0 install with custom settings and datastore
# ---------------------------------------------------------------------------
printf '\n--- setup v0.1.0 installed and running ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
p3_clear_mock_logs
p3_run_install --version 0.1.0
assert_rc "baseline v0.1.0 install exits 0" 0 "$WD_RC"
p3_assert_current_version "baseline v0.1.0" 0.1.0
p3_assert_installed_links "baseline v0.1.0" 0.1.0
assert_service_running "baseline v0.1.0"

kv_set "$P3_SETTINGS" EGRESS_REGION '"CH"'
kv_set "$P3_SETTINGS" SOCKS_PORT 10811
printf '# user update-preservation sentinel\n' >> "$P3_SETTINGS"
chmod 600 "$P3_SETTINGS"
cp "$P3_SETTINGS" "$ROOT/settings.expected"
printf 'datastore-sentinel-v010\n' > "$P3_DATA_DIR/sentinel.txt"
cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
pass "custom settings and datastore sentinel created"

# ---------------------------------------------------------------------------
# 1. Tampered install.sh fails CLI SHA verification before installer runs
# ---------------------------------------------------------------------------
printf '\n--- update verifies install.sh SHA before running installer ---\n'
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
printf '\n# tampered install asset\n' >> "$P3_RELEASE_DIR/v0.2.0/install.sh"
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
p3_clear_mock_logs
p3_run_cli update
assert_rc "tampered install.sh update exits 1" 1 "$WD_RC"
_comb=$(combined_output)
if printf '%s\n' "$_comb" | grep_i 'sha|checksum|hash|mismatch|install\.sh'; then
    pass "tampered install.sh reports verification failure"
else
    fail "tampered install.sh reports verification failure"
fi
assert_file_contains "CLI update downloaded install.sh asset" \
    "$P3_MOCKCONF/curl.log" "/download/v0.2.0/install.sh"
assert_file_contains "CLI update downloaded SHA256SUMS asset" \
    "$P3_MOCKCONF/curl.log" "/download/v0.2.0/SHA256SUMS"
assert_eq "tampered install.sh aborts before download of archive" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "psiphon-keenetic-0.2.0-aarch64.tar.gz")"
assert_path_gone "tampered update did not create 0.2.0 version dir" "$P3_LIB_DIR/0.2.0"
p3_assert_current_version "after tampered update" 0.1.0
p3_assert_installed_links "after tampered update" 0.1.0
assert_files_equal "after tampered update: settings bytes unchanged" \
    "$ROOT/settings.expected" "$P3_SETTINGS"
assert_files_equal "after tampered update: datastore sentinel unchanged" \
    "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
assert_eq "after tampered update: supervisor PID unchanged" "$_old_sup" \
    "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
assert_eq "after tampered update: client PID unchanged" "$_old_cli" \
    "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
assert_service_running "after tampered update"
p3_assert_no_temp_leftovers "after tampered update"

# ---------------------------------------------------------------------------
# 2. Happy update v0.1.0 -> v0.2.0 via CLI (latest resolution)
# ---------------------------------------------------------------------------
printf '\n--- CLI update v0.1.0 -> v0.2.0 ---\n'
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
p3_clear_mock_logs
p3_run_cli update
assert_rc "CLI update to latest v0.2.0 exits 0" 0 "$WD_RC"
_out=$(cat "$ROOT/out")
assert_contains "CLI update reports updated old -> new" "$_out" \
    "updated psiphon-keenetic 0.1.0 -> 0.2.0"
assert_file_contains "CLI update downloaded install.sh" "$P3_MOCKCONF/curl.log" \
    "/download/v0.2.0/install.sh"
assert_file_contains "installer downloaded 0.2.0 archive" "$P3_MOCKCONF/curl.log" \
    "/download/v0.2.0/psiphon-keenetic-0.2.0-aarch64.tar.gz"
assert_file_contains "installer downloaded 0.2.0 SHA256SUMS" "$P3_MOCKCONF/curl.log" \
    "/download/v0.2.0/SHA256SUMS"
p3_assert_current_version "updated 0.2.0" 0.2.0
p3_assert_active_layout "updated 0.2.0" 0.2.0
p3_assert_installed_links "updated 0.2.0" 0.2.0
only_active_entries "updated 0.2.0" 0.1.0 0.2.0
assert_file_contains "updated 0.2.0 manifest ARCH=aarch64" \
    "$P3_LIB_DIR/0.2.0/manifest" "ARCH=aarch64"
assert_files_equal "update preserves settings bytes" \
    "$ROOT/settings.expected" "$P3_SETTINGS"
assert_file_mode "update preserves settings mode 600" "$P3_SETTINGS" "-rw-------"
assert_files_equal "update preserves datastore sentinel bytes" \
    "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
assert_file_mode "update preserves datastore dir mode 700" "$P3_DATA_DIR" "drwx------"
assert_service_running "updated 0.2.0 service"
assert_service_pids_changed "updated 0.2.0" "$_old_sup" "$_old_cli"
p3_assert_no_temp_leftovers "updated 0.2.0"

# ---------------------------------------------------------------------------
# 3. Already up to date without --force does not download installer
# ---------------------------------------------------------------------------
printf '\n--- update already up to date without --force ---\n'
_cur_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_cur_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
p3_clear_mock_logs
p3_run_cli update
assert_rc "already up to date exits 0" 0 "$WD_RC"
assert_contains "already up to date message" "$(cat "$ROOT/out")" \
    "already up to date (0.2.0)"
assert_eq "already up to date downloads no install.sh" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "install.sh")"
assert_eq "already up to date downloads no archive" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "psiphon-keenetic-")"
assert_eq "already up to date leaves supervisor PID" "$_cur_sup" \
    "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
assert_eq "already up to date leaves client PID" "$_cur_cli" \
    "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
assert_files_equal "already up to date leaves settings bytes" \
    "$ROOT/settings.expected" "$P3_SETTINGS"
assert_files_equal "already up to date leaves datastore sentinel" \
    "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
p3_assert_current_version "already up to date" 0.2.0
only_active_entries "already up to date" 0.1.0 0.2.0
p3_assert_no_temp_leftovers "already up to date"

# Explicit --version already up to date also avoids installer download.
p3_clear_mock_logs
p3_run_cli update --version 0.2.0
assert_rc "explicit --version already up to date exits 0" 0 "$WD_RC"
assert_contains "explicit --version already up to date message" "$(cat "$ROOT/out")" \
    "already up to date (0.2.0)"
assert_eq "explicit --version already up to date downloads no install.sh" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "install.sh")"

# ---------------------------------------------------------------------------
# 4. CLI update usage errors rc2 and update-mode config flags rejected rc2
# ---------------------------------------------------------------------------
printf '\n--- update usage errors and update-mode flag rejection ---\n'
assert_update_usage_error "update unknown option" --bogus
assert_update_usage_error "update positional extra" extra
assert_update_usage_error "update missing --version arg" --version
assert_update_usage_error "update extra after --version" --version 0.2.0 extra
assert_update_flag_rejected "update rejects --region" --region US
assert_update_flag_rejected "update rejects --socks-port" --socks-port 10810
assert_update_flag_rejected "update rejects --http-port" --http-port 8080
assert_update_flag_rejected "update rejects --no-watchdog" --no-watchdog

# ---------------------------------------------------------------------------
# 5. Broken new binary v0.3.0 -> update fails and rolls back to v0.2.0
# ---------------------------------------------------------------------------
printf '\n--- update with broken new binary rolls back ---\n'
p3_make_release 0.3.0 broken
p3_set_latest 0.3.0
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
p3_clear_mock_logs
p3_run_cli update
assert_rollback_state "broken 0.3.0 update" 0.2.0 "$_old_sup" "$_old_cli"
only_active_entries "broken 0.3.0 update" 0.1.0 0.2.0
assert_path_gone "broken update removed new 0.3.0 dir" "$P3_LIB_DIR/0.3.0"
assert_file_contains "broken update downloaded 0.3.0 archive" "$P3_MOCKCONF/curl.log" \
    "/download/v0.3.0/psiphon-keenetic-0.3.0-aarch64.tar.gz"
assert_file_contains "broken update downloaded install.sh" "$P3_MOCKCONF/curl.log" \
    "/download/v0.3.0/install.sh"
assert_file_contains "rollback started old service init" "$P3_MOCKCONF/curl.log" \
    "/download/v0.3.0/"

# ---------------------------------------------------------------------------
# 6. Same-version --force succeeds (replaces version dir and service)
# ---------------------------------------------------------------------------
printf '\n--- same-version update --force succeeds ---\n'
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
printf 'old-version-dir-marker\n' > "$P3_LIB_DIR/0.2.0/force-marker"
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
p3_clear_mock_logs
p3_run_cli update --force --version v0.2.0
assert_rc "same-version --force update exits 0" 0 "$WD_RC"
assert_not_contains "same-version --force does not say already up to date" \
    "$(cat "$ROOT/out")" "already up to date"
assert_file_contains "same-version --force downloaded install.sh" \
    "$P3_MOCKCONF/curl.log" "/download/v0.2.0/install.sh"
assert_file_contains "same-version --force downloaded 0.2.0 archive" \
    "$P3_MOCKCONF/curl.log" "/download/v0.2.0/psiphon-keenetic-0.2.0-aarch64.tar.gz"
p3_assert_current_version "same-version force" 0.2.0
p3_assert_active_layout "same-version force" 0.2.0
p3_assert_installed_links "same-version force" 0.2.0
only_active_entries "same-version force" 0.1.0 0.2.0
assert_path_gone "same-version force replaced old version dir content" \
    "$P3_LIB_DIR/0.2.0/force-marker"
assert_files_equal "same-version force preserves settings bytes" \
    "$ROOT/settings.expected" "$P3_SETTINGS"
assert_files_equal "same-version force preserves datastore sentinel" \
    "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
assert_service_running "same-version force service"
assert_service_pids_changed "same-version force" "$_old_sup" "$_old_cli"
p3_assert_no_temp_leftovers "same-version force"

# ---------------------------------------------------------------------------
# 7. Broken same-version --force rolls back and restores old version dir
# ---------------------------------------------------------------------------
printf '\n--- broken same-version --force rolls back and restores old dir ---\n'
printf 'keep-marker-old-dir\n' > "$P3_LIB_DIR/0.2.0/keep-marker"
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
p3_make_release 0.2.0 broken
p3_set_latest 0.2.0
p3_clear_mock_logs
p3_run_cli update --force --version 0.2.0
assert_rollback_state "broken same-version force" 0.2.0 "$_old_sup" "$_old_cli"
assert_file_exists "same-version rollback restored old version dir" \
    "$P3_LIB_DIR/0.2.0/keep-marker"
assert_file_contains "same-version rollback restore marker content" \
    "$P3_LIB_DIR/0.2.0/keep-marker" "keep-marker-old-dir"
assert_file_contains "broken same-version force downloaded archive" \
    "$P3_MOCKCONF/curl.log" "/download/v0.2.0/psiphon-keenetic-0.2.0-aarch64.tar.gz"

finish_tests
