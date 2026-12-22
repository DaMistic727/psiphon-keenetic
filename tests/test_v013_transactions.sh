#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (v0.1.3): transactional update keeps one previous version and prunes
# older ones; stopped service stays stopped across successful and failed
# updates/rollbacks; manual psiphon rollback (running/stopped/no previous);
# recovery of interrupted transactions via installer, CLI and standalone init;
# pre-existing target version directory is preserved when backup was not moved.
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

write_version_links() {
    _wvl_ver=$1
    _wvl_base="$P3_LIB_DIR/$_wvl_ver"
    rm -f "$P3_PREFIX/bin/psiphon" \
        "$P3_PREFIX/sbin/psiphon-run" \
        "$P3_PREFIX/sbin/psiphon-supervisor" \
        "$P3_PREFIX/sbin/psiphon-watchdog" \
        "$P3_PREFIX/sbin/psiphon-watchdogd" \
        "$P3_PREFIX/sbin/psiphon-tunnel-core" \
        "$P3_INIT" \
        "$P3_TEMPLATE"
    ln -s "$_wvl_base/bin/psiphon" "$P3_PREFIX/bin/psiphon"
    ln -s "$_wvl_base/sbin/psiphon-run" "$P3_PREFIX/sbin/psiphon-run"
    ln -s "$_wvl_base/sbin/psiphon-supervisor" "$P3_PREFIX/sbin/psiphon-supervisor"
    ln -s "$_wvl_base/sbin/psiphon-watchdog" "$P3_PREFIX/sbin/psiphon-watchdog"
    ln -s "$_wvl_base/sbin/psiphon-watchdogd" "$P3_PREFIX/sbin/psiphon-watchdogd"
    ln -s "$_wvl_base/sbin/psiphon-tunnel-core" "$P3_PREFIX/sbin/psiphon-tunnel-core"
    ln -s "$_wvl_base/etc/init.d/S99psiphon" "$P3_INIT"
    ln -s "$_wvl_base/etc/psiphon/psiphon.config.in" "$P3_TEMPLATE"
}

write_transaction_fixture() {
    _wtf_op=$1
    _wtf_phase=$2
    _wtf_from=$3
    _wtf_to=$4
    _wtf_backup=$5
    _wtf_was_running=$6
    _wtf_snapshot=${7:-0}
    {
        printf 'version=1\n'
        printf 'op=%s\n' "$_wtf_op"
        printf 'phase=%s\n' "$_wtf_phase"
        printf 'from=%s\n' "$_wtf_from"
        printf 'to=%s\n' "$_wtf_to"
        printf 'backup=%s\n' "$_wtf_backup"
        printf 'was_running=%s\n' "$_wtf_was_running"
        printf 'fresh=0\n'
        printf 'settings_snapshot=%s\n' "$_wtf_snapshot"
    } > "$P3_LIB_DIR/.transaction"
}

prepare_snapshot_fixture() {
    # Simulate an interrupted flagged reinstall/update: old settings saved in
    # the durable snapshot, settings modified by flags, target half-installed.
    cp "$P3_SETTINGS" "$ROOT/settings.previous"
    cp "$ROOT/settings.previous" "$P3_LIB_DIR/.settings.prev"
    kv_set "$P3_SETTINGS" EGRESS_REGION '"DE"'
    kv_set "$P3_SETTINGS" SOCKS_PORT 10999
    kv_set "$P3_SETTINGS" WATCHDOG_ENABLED 0
    cp -R "$P3_LIB_DIR/0.1.0" "$P3_LIB_DIR/0.9.0"
    printf '0.9.0\n' > "$P3_LIB_DIR/current"
    write_version_links 0.9.0
}

prepare_backup_failure_fixture() {
    cp -R "$P3_LIB_DIR/0.1.0" "$P3_LIB_DIR/.old.999"
    printf 'half-installed\n' > "$P3_LIB_DIR/0.1.0/half-marker"
    printf '0.1.0\n' > "$P3_LIB_DIR/current"
    write_version_links 0.1.0
    write_transaction_fixture update activating 0.2.0 0.1.0 .old.999 0 0
}

make_failing_mv_path() {
    _mfm_dest=$1
    mkdir -p "${_mfm_dest%/*}"
    _mfm_real=$(PATH="$BASE_PATH" command -v mv 2>/dev/null || true)
    [ -n "$_mfm_real" ] || _mfm_real=/bin/mv
    cat > "$_mfm_dest" <<EOF
#!/bin/sh
case " \$* " in
    *"\${PSIPHON_TEST_FAIL_MV:?-}"*) exit 1 ;;
esac
exec "$_mfm_real" "\$@"
EOF
    chmod 755 "$_mfm_dest"
}

make_failing_mv() {
    make_failing_mv_path "$ROOT/failmv/mv"
}

make_failing_rm_path() {
    _mfr_dest=$1
    mkdir -p "${_mfr_dest%/*}"
    _mfr_real=$(PATH="$BASE_PATH" command -v rm 2>/dev/null || true)
    [ -n "$_mfr_real" ] || _mfr_real=/bin/rm
    cat > "$_mfr_dest" <<EOF
#!/bin/sh
case " \$* " in
    *"\${PSIPHON_TEST_FAIL_RM:?-}"*) exit 1 ;;
esac
exec "$_mfr_real" "\$@"
EOF
    chmod 755 "$_mfr_dest"
}

make_noop_rm_path() {
    _mnr_dest=$1
    mkdir -p "${_mnr_dest%/*}"
    _mnr_real=$(PATH="$BASE_PATH" command -v rm 2>/dev/null || true)
    [ -n "$_mnr_real" ] || _mnr_real=/bin/rm
    cat > "$_mnr_dest" <<EOF
#!/bin/sh
case " \$* " in
    *"\${PSIPHON_TEST_NOOP_RM:?-}"*) exit 0 ;;
esac
exec "$_mnr_real" "\$@"
EOF
    chmod 755 "$_mnr_dest"
}

make_kill_after_rm_path() {
    _mkr_dest=$1
    mkdir -p "${_mkr_dest%/*}"
    _mkr_real=$(PATH="$BASE_PATH" command -v rm 2>/dev/null || true)
    [ -n "$_mkr_real" ] || _mkr_real=/bin/rm
    cat > "$_mkr_dest" <<EOF
#!/bin/sh
case " \$* " in
    *"\${PSIPHON_TEST_KILL_RM:?-}"*)
        "$_mkr_real" "\$@" || exit \$?
        kill -KILL "\$PPID" 2>/dev/null || true
        exit 0
        ;;
esac
exec "$_mkr_real" "\$@"
EOF
    chmod 755 "$_mkr_dest"
}

install_stable_link_fail_wrapper() {
    _islf_real="$P3_SYSTEM_ALLOWED/ln"
    _islf_target="$P3_PREFIX/bin/psiphon.tmp."
    cat > "$P3_MOCKBIN/ln" <<EOF
#!/bin/sh
case " \$* " in
    *"${_islf_target}"*)
        if [ ! -e "\$PSIPHON_ROOT/ln.failed" ]; then
            : > "\$PSIPHON_ROOT/ln.failed"
            exit 1
        fi
        ;;
esac
exec "$_islf_real" "\$@"
EOF
    chmod 755 "$P3_MOCKBIN/ln"
}

prepare_backup_failure_root() {
    p3_reset_installed_root
    p3_make_release 0.2.0 working
    p3_run_install --update --version 0.2.0
    p3_stop_service
    prepare_backup_failure_fixture
}

printf '\n--- update chain keeps one previous version and prunes older ---\n'
p3_reset_installed_root
cp "$P3_SETTINGS" "$ROOT/settings.expected"
p3_make_release 0.2.0 working
p3_make_release 0.3.0 working
p3_clear_mock_logs
p3_run_install --update --version 0.2.0
assert_rc "update 0.1.0 -> 0.2.0 exits 0" 0 "$WD_RC"
p3_assert_current_version "after 0.2.0" 0.2.0
assert_eq "after 0.2.0: active + previous kept" "0.1.0 0.2.0 current " \
    "$(p3_lib_entries)"
p3_run_install --update --version 0.3.0
assert_rc "update 0.2.0 -> 0.3.0 exits 0" 0 "$WD_RC"
p3_assert_current_version "after 0.3.0" 0.3.0
assert_eq "after 0.3.0: only 0.2.0 previous + active kept" "0.2.0 0.3.0 current " \
    "$(p3_lib_entries)"
assert_path_gone "0.1.0 pruned after second update" "$P3_LIB_DIR/0.1.0"
assert_service_running "after update chain"

printf '\n--- manual rollback running service and stopped service state ---\n'
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
p3_run_cli rollback
assert_rc "manual rollback exits 0" 0 "$WD_RC"
assert_contains "manual rollback prints result" "$(combined_output)" \
    "rolled back 0.3.0 -> 0.2.0"
p3_assert_current_version "after rollback to 0.2.0" 0.2.0
p3_assert_installed_links "after rollback to 0.2.0" 0.2.0
assert_eq "rollback preserves both version dirs" "0.2.0 0.3.0 current " \
    "$(p3_lib_entries)"
assert_service_running "after manual rollback"
_new_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
assert_ne "rollback restarted supervisor" "$_old_sup" "$_new_sup"
assert_files_equal "rollback preserves settings" "$ROOT/settings.expected" "$P3_SETTINGS"

p3_stop_service
assert_service_stopped "before stopped rollback"
p3_run_cli rollback
assert_rc "stopped rollback exits 0" 0 "$WD_RC"
assert_contains "stopped rollback says service left stopped" "$(combined_output)" \
    "service was stopped before rollback; left stopped"
p3_assert_current_version "after stopped rollback" 0.3.0
assert_service_stopped "after stopped rollback"
assert_file_absent "stopped rollback leaves no supervisor pidfile" \
    "$P3_RUN_DIR/supervisor.pid"

printf '\n--- rollback without previous version fails cleanly ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
p3_run_install --version 0.1.0
assert_rc "single-version fresh install exits 0" 0 "$WD_RC"
p3_run_cli rollback
assert_rc "rollback with no previous version exits 1" 1 "$WD_RC"
assert_contains "rollback no previous explains" "$(combined_output)" "no previous version"
assert_service_running "single version still running after failed rollback"

printf '\n--- update of stopped service stays stopped; failed update rollback stays stopped ---\n'
p3_stop_service
assert_service_stopped "stopped before stopped update"
p3_make_release 0.4.0 working
p3_make_release 0.5.0 broken
p3_run_cli update --version 0.4.0
assert_rc "CLI update of stopped service exits 0" 0 "$WD_RC"
assert_contains "stopped update reports left stopped" "$(combined_output)" \
    "service was stopped before update; left stopped"
p3_assert_current_version "stopped update current 0.4.0" 0.4.0
p3_assert_installed_links "stopped update links 0.4.0" 0.4.0
assert_service_stopped "after stopped update"
p3_run_install --update --version 0.5.0
assert_rc "broken update of stopped service exits 1" 1 "$WD_RC"
assert_contains "broken stopped update reports rollback" "$(combined_output)" \
    "rolled back to 0.4.0"
p3_assert_current_version "failed stopped update restores 0.4.0" 0.4.0
assert_service_stopped "after failed stopped update"
assert_eq "failed stopped update leaves only previous/current dirs" \
    "0.1.0 0.4.0 current " "$(p3_lib_entries)"

printf '\n--- slowly-exiting broken binary is detected and rolled back ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_make_release 0.6.0 slow_broken
p3_set_latest 0.6.0
p3_run_install --version 0.1.0
assert_rc "slow-broken setup install exits 0" 0 "$WD_RC"
p3_run_install --update --version 0.6.0
assert_rc "slow-broken update exits 1 and rolls back" 1 "$WD_RC"
assert_contains "slow-broken update reports rollback" "$(combined_output)" \
    "rolled back to 0.1.0"
p3_assert_current_version "slow-broken rollback restores 0.1.0" 0.1.0
assert_path_gone "slow-broken version dir removed" "$P3_LIB_DIR/0.6.0"
assert_service_running "slow-broken rollback service"

printf '\n--- interrupted update transaction recovered by installer ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
p3_run_install --version 0.1.0
assert_rc "interrupt-recovery setup install exits 0" 0 "$WD_RC"
p3_run_install --update --version 0.2.0
assert_rc "interrupt-recovery setup update exits 0" 0 "$WD_RC"
# Simulate an activation killed after pointer/links moved to 0.9.0.
printf 'keep-marker-old\n' > "$P3_LIB_DIR/0.1.0/keep-marker"
cp -R "$P3_LIB_DIR/0.2.0" "$P3_LIB_DIR/0.9.0"
printf '0.9.0\n' > "$P3_LIB_DIR/current"
write_version_links 0.9.0
write_transaction_fixture update activating 0.2.0 0.9.0 "" 1
sleep 1
p3_run_install --update --version 0.2.0
assert_rc "installer recovery run exits 0" 0 "$WD_RC"
assert_contains "installer recovery reports unfinished transaction" \
    "$(combined_output)" "recovering unfinished update transaction"
p3_assert_current_version "installer recovery restores 0.2.0" 0.2.0
p3_assert_installed_links "installer recovery relinks 0.2.0" 0.2.0
assert_path_gone "installer recovery removes half-installed 0.9.0" "$P3_LIB_DIR/0.9.0"
assert_path_gone "installer recovery removes transaction file" "$P3_LIB_DIR/.transaction"
assert_file_contains "installer recovery restarted old service" \
    "$P3_RUN_DIR/supervisor.state" "state=running"
assert_service_running "after installer recovery"

printf '\n--- interrupted prepared downgrade keeps pre-existing target dir ---\n'
write_transaction_fixture update prepared 0.2.0 0.1.0 .old.999 1
p3_run_cli start
assert_rc "CLI start recovers prepared transaction" 0 "$WD_RC"
assert_contains "CLI recovery reports restored version" "$(combined_output)" \
    "restored 0.2.0"
p3_assert_current_version "prepared recovery keeps current 0.2.0" 0.2.0
assert_file_exists "pre-existing 0.1.0 target dir preserved" "$P3_LIB_DIR/0.1.0/keep-marker"
assert_path_gone "transaction consumed by CLI recovery" "$P3_LIB_DIR/.transaction"
assert_service_running "after CLI prepared recovery"

printf '\n--- interrupted activation with backup restored by CLI start ---\n'
cp -R "$P3_LIB_DIR/0.1.0" "$P3_LIB_DIR/.old.999"
printf 'new-half-installed\n' > "$P3_LIB_DIR/0.1.0/half-marker"
printf '0.1.0\n' > "$P3_LIB_DIR/current"
write_version_links 0.1.0
write_transaction_fixture update activating 0.2.0 0.1.0 .old.999 1
p3_run_cli start
assert_rc "CLI start recovers backed-up target" 0 "$WD_RC"
p3_assert_current_version "backup recovery restores current 0.2.0" 0.2.0
p3_assert_installed_links "backup recovery relinks 0.2.0" 0.2.0
assert_path_gone "backup recovery removed half-installed marker" \
    "$P3_LIB_DIR/0.1.0/half-marker"
assert_file_exists "backup recovery restored original 0.1.0 marker" \
    "$P3_LIB_DIR/0.1.0/keep-marker"
assert_path_gone "backup recovery removed backup dir" "$P3_LIB_DIR/.old.999"
assert_path_gone "backup recovery removed transaction" "$P3_LIB_DIR/.transaction"
assert_service_running "after CLI backup recovery"

printf '\n--- interrupted transaction recovered by standalone init start ---\n'
p3_stop_service
assert_service_stopped "before init recovery"
cp -R "$P3_LIB_DIR/0.2.0" "$P3_LIB_DIR/0.9.0"
printf '0.9.0\n' > "$P3_LIB_DIR/current"
write_version_links 0.9.0
write_transaction_fixture update activating 0.2.0 0.9.0 "" 0
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "standalone init start recovers txn" 0 "$WD_RC"
assert_contains "init recovery reports restored version" "$(combined_output)" \
    "recovered unfinished update; restored 0.2.0"
p3_assert_current_version "init recovery restores 0.2.0" 0.2.0
assert_path_gone "init recovery removes 0.9.0" "$P3_LIB_DIR/0.9.0"
assert_service_running "after init recovery"
p3_stop_service

printf '\n--- interrupted manual rollback preserves pre-existing target version dir ---\n'
write_version_links 0.2.0
printf '0.2.0\n' > "$P3_LIB_DIR/current"
write_transaction_fixture rollback activating 0.2.0 0.1.0 "" 0
p3_run_cli start
assert_rc "interrupted rollback recovery start exits 0" 0 "$WD_RC"
p3_assert_current_version "interrupted rollback restores pre-op current 0.2.0" 0.2.0
p3_assert_installed_links "interrupted rollback relinks 0.2.0" 0.2.0
assert_file_exists "interrupted rollback preserves previous 0.1.0 directory" \
    "$P3_LIB_DIR/0.1.0/keep-marker"
assert_file_exists "interrupted rollback preserves previous 0.1.0 manifest" \
    "$P3_LIB_DIR/0.1.0/manifest"
assert_path_gone "interrupted rollback consumes transaction" "$P3_LIB_DIR/.transaction"
assert_service_running "after interrupted rollback recovery"
p3_stop_service

printf '\n--- interrupted fresh install removes fresh settings/data via recovery ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
install_script "$REPO_DIR/bin/psiphon" "$ROOT/cli-copy"
export P3_CLI_PATH="$ROOT/cli-copy"
mkdir -p "$P3_LIB_DIR/0.1.0/bin" "$P3_PREFIX/bin" "$P3_PREFIX/sbin" \
    "$P3_PREFIX/etc/init.d" "$P3_PREFIX/etc/psiphon" "$P3_DATA_DIR"
printf '#!/bin/sh\nexit 0\n' > "$P3_LIB_DIR/0.1.0/bin/psiphon"
chmod 755 "$P3_LIB_DIR/0.1.0/bin/psiphon"
printf 'FORMAT_VERSION=1\nPACKAGE_VERSION=0.1.0\nARCH=aarch64\n' > "$P3_LIB_DIR/0.1.0/manifest"
printf '0.1.0\n' > "$P3_LIB_DIR/current"
printf 'EGRESS_REGION=""\n' > "$P3_SETTINGS"
printf '{}\n' > "$P3_CONFIG"
ln -s "$P3_LIB_DIR/0.1.0/bin/psiphon" "$P3_PREFIX/bin/psiphon"
cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=1
op=install
phase=activating
from=
to=0.1.0
backup=
was_running=0
fresh=1
settings_existed=0
data_existed=0
EOF
p3_run_cli rollback
assert_rc "fresh recovery then rollback fails because nothing installed" 1 "$WD_RC"
assert_path_gone "fresh recovery removed half-installed version dir" "$P3_LIB_DIR/0.1.0"
assert_path_gone "fresh recovery removed current pointer" "$P3_LIB_DIR/current"
assert_path_gone "fresh recovery removed stable bin link" "$P3_PREFIX/bin/psiphon"
assert_path_gone "fresh recovery removed freshly created settings" "$P3_SETTINGS"
assert_path_gone "fresh recovery removed generated config" "$P3_CONFIG"
assert_path_gone "fresh recovery removed freshly created data dir" "$P3_DATA_DIR"
assert_path_gone "fresh recovery removed transaction file" "$P3_LIB_DIR/.transaction"

printf '\n--- invalid transaction metadata cannot escape install dir ---\n'
p3_reset_installed_root
p3_stop_service
printf 'outside-sentinel\n' > "$ROOT/outside-sentinel"
cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=1
op=update
phase=activating
from=0.1.0
to=../../outside-sentinel
backup=
was_running=1
fresh=0
EOF
p3_run_cli start
assert_rc "CLI refuses invalid transaction target" 1 "$WD_RC"
assert_contains "CLI reports invalid transaction target" "$(combined_output)" \
    "refusing invalid transaction target version"
assert_file_exists "invalid transaction target did not delete outside sentinel" \
    "$ROOT/outside-sentinel"
p3_assert_current_version "invalid transaction leaves current unchanged" 0.1.0
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "init refuses invalid transaction target" 1 "$WD_RC"
assert_contains "init reports invalid transaction metadata" "$(combined_output)" \
    "refusing invalid transaction metadata"
assert_file_exists "init invalid transaction target sentinel intact" \
    "$ROOT/outside-sentinel"
rm -f "$P3_LIB_DIR/.transaction"
p3_run_cli start
assert_rc "service start works after invalid transaction removed" 0 "$WD_RC"
p3_stop_service

printf '\n--- committed recovery refuses to delete backup when target is missing ---\n'
p3_reset_installed_root
p3_make_release 0.2.0 working
p3_run_install --update --version 0.2.0
assert_rc "committed-missing-target setup exits 0" 0 "$WD_RC"
p3_stop_service
p3_prepare_cli_copy || exit 1
cp -R "$P3_LIB_DIR/0.1.0" "$P3_LIB_DIR/.old.999"
printf '0.2.0\n' > "$P3_LIB_DIR/current"
rm -rf "$P3_LIB_DIR/0.2.0"
write_transaction_fixture update committed 0.1.0 0.2.0 .old.999 1
p3_run_cli start
assert_rc "committed recovery fails when target version is missing" 1 "$WD_RC"
assert_contains "committed missing-target explains refusal" "$(combined_output)" \
    "cannot finish committed transaction"
assert_file_exists "committed missing-target keeps backup version" "$P3_LIB_DIR/.old.999/manifest"
assert_file_exists "committed missing-target keeps transaction" \
    "$P3_LIB_DIR/.transaction"
assert_service_stopped "no half-committed service started"

printf '\n--- CLI start recovers transaction even when init symlink is broken ---\n'
p3_reset_installed_root
p3_make_release 0.2.0 working
p3_run_install --update --version 0.2.0
assert_rc "broken-init recovery setup update exits 0" 0 "$WD_RC"
p3_prepare_cli_copy || exit 1
cp -R "$P3_LIB_DIR/0.2.0" "$P3_LIB_DIR/0.9.0"
printf '0.9.0\n' > "$P3_LIB_DIR/current"
write_version_links 0.9.0
rm -f "$P3_INIT"
write_transaction_fixture update activating 0.2.0 0.9.0 "" 1
p3_run_cli start
assert_rc "CLI start recovers broken-init transaction" 0 "$WD_RC"
assert_contains "broken-init recovery restores version" "$(combined_output)" \
    "restored 0.2.0"
p3_assert_current_version "broken-init recovery current 0.2.0" 0.2.0
p3_assert_installed_links "broken-init recovery relinks 0.2.0" 0.2.0
assert_path_gone "broken-init recovery removes 0.9.0" "$P3_LIB_DIR/0.9.0"
assert_service_running "after broken-init recovery"

printf '\n--- committed transaction cleanup is finished without rollback ---\n'
p3_reset_installed_root
p3_make_release 0.2.0 working
p3_run_install --update --version 0.2.0
assert_rc "committed recovery setup update exits 0" 0 "$WD_RC"
p3_stop_service
write_version_links 0.2.0
printf '0.2.0\n' > "$P3_LIB_DIR/current"
cp -R "$P3_LIB_DIR/0.1.0" "$P3_LIB_DIR/.old.999"
write_transaction_fixture update committed 0.1.0 0.2.0 .old.999 1
p3_run_cli start
assert_rc "committed recovery start exits 0" 0 "$WD_RC"
p3_assert_current_version "committed recovery keeps new version" 0.2.0
assert_path_gone "committed recovery removes backup" "$P3_LIB_DIR/.old.999"
assert_path_gone "committed recovery removes txn" "$P3_LIB_DIR/.transaction"
assert_service_running "after committed cleanup"

printf '\n--- SIGKILL during flagged reinstall keeps snapshot and recovers ---\n'
p3_reset_installed_root
cp "$P3_SETTINGS" "$ROOT/settings.before_reinstall"
"$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.1.0 --force \
    --region DE --socks-port 10999 --no-watchdog \
    < /dev/null > "$ROOT/out.kill" 2> "$ROOT/err.kill" &
_reinstall_pid=$!
track_pid "$_reinstall_pid"
_reinstall_ready=0
_ri=0
while [ "$_ri" -lt 30 ]; do
    _backup_seen=0
    for _bd in "$P3_LIB_DIR"/.old.*; do
        if [ -d "$_bd" ]; then
            _backup_seen=1
        fi
    done
    if grep -F -q 'EGRESS_REGION="DE"' "$P3_SETTINGS" 2>/dev/null && \
       grep -F -q 'SOCKS_PORT=10999' "$P3_SETTINGS" 2>/dev/null && \
       grep -q '^phase=activating' "$P3_LIB_DIR/.transaction" 2>/dev/null && \
       [ "$_backup_seen" = 1 ]; then
        _reinstall_ready=1
        break
    fi
    sleep 1
    _ri=$((_ri + 1))
done
assert_eq "flagged reinstall reached activating with backup/snapshot" 1 "$_reinstall_ready"
if test_pid_alive "$_reinstall_pid"; then
    kill -KILL "$_reinstall_pid" 2>/dev/null || true
    pass "flagged reinstall killed with SIGKILL during activation"
else
    fail "flagged reinstall killed with SIGKILL during activation (already exited)"
fi
wait "$_reinstall_pid" 2>/dev/null
_kill_rc=$?
assert_ne "SIGKILLed reinstall exits nonzero" "0" "$_kill_rc"
wait_pid_gone "$_reinstall_pid" 30 || true
assert_file_exists "settings snapshot survives SIGKILL" "$P3_LIB_DIR/.settings.prev"
assert_file_exists "transaction survives SIGKILL" "$P3_LIB_DIR/.transaction"
assert_file_contains "explicit flag settings were applied before SIGKILL" \
    "$P3_SETTINGS" 'EGRESS_REGION="DE"'
p3_run_install --version 0.1.0
assert_rc "installer recovery after SIGKILL exits 0" 0 "$WD_RC"
assert_contains "installer recovery reports unfinished transaction" \
    "$(combined_output)" "recovering unfinished update transaction"
assert_contains "installer recovery reports restarted old version" \
    "$(combined_output)" "recovered and restarted 0.1.0"
assert_files_equal "recovery restored pre-reinstall settings" \
    "$ROOT/settings.before_reinstall" "$P3_SETTINGS"
assert_path_gone "recovery consumed settings snapshot" "$P3_LIB_DIR/.settings.prev"
assert_path_gone "recovery consumed transaction" "$P3_LIB_DIR/.transaction"
assert_eq "recovery left only active version" "0.1.0 current " "$(p3_lib_entries)"
p3_assert_current_version "after SIGKILL reinstall recovery" 0.1.0
p3_assert_installed_links "after SIGKILL reinstall recovery" 0.1.0
assert_service_running "after SIGKILL reinstall recovery"
p3_assert_no_temp_leftovers "after SIGKILL reinstall recovery"
p3_stop_service

printf '\n--- settings snapshot is restored by CLI, init and installer recovery ---\n'
p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
p3_run_cli start
assert_rc "CLI recovery restores settings snapshot" 0 "$WD_RC"
assert_contains "CLI snapshot recovery reports restored version" \
    "$(combined_output)" "restored 0.1.0"
assert_files_equal "CLI recovery restored previous settings" \
    "$ROOT/settings.previous" "$P3_SETTINGS"
assert_path_gone "CLI recovery removed snapshot" "$P3_LIB_DIR/.settings.prev"
assert_path_gone "CLI recovery removed half target" "$P3_LIB_DIR/0.9.0"
assert_path_gone "CLI recovery consumed transaction" "$P3_LIB_DIR/.transaction"
p3_assert_current_version "after CLI snapshot recovery" 0.1.0
assert_service_running "after CLI snapshot recovery"
p3_stop_service

p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "init recovery restores settings snapshot" 0 "$WD_RC"
assert_contains "init snapshot recovery reports restored version" \
    "$(combined_output)" "recovered unfinished update; restored 0.1.0"
assert_files_equal "init recovery restored previous settings" \
    "$ROOT/settings.previous" "$P3_SETTINGS"
assert_path_gone "init recovery removed snapshot" "$P3_LIB_DIR/.settings.prev"
assert_path_gone "init recovery removed half target" "$P3_LIB_DIR/0.9.0"
assert_path_gone "init recovery consumed transaction" "$P3_LIB_DIR/.transaction"
p3_assert_current_version "after init snapshot recovery" 0.1.0
assert_service_running "after init snapshot recovery"
p3_stop_service

p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
p3_run_install --version 0.1.0
assert_rc "installer recovery restores settings snapshot" 0 "$WD_RC"
assert_contains "installer snapshot recovery reports restored version" \
    "$(combined_output)" "recovered 0.1.0 (service left stopped)"
assert_files_equal "installer recovery restored previous settings" \
    "$ROOT/settings.previous" "$P3_SETTINGS"
assert_path_gone "installer recovery removed snapshot" "$P3_LIB_DIR/.settings.prev"
assert_path_gone "installer recovery removed half target" "$P3_LIB_DIR/0.9.0"
assert_path_gone "installer recovery consumed transaction" "$P3_LIB_DIR/.transaction"
p3_assert_current_version "after installer snapshot recovery" 0.1.0
assert_service_stopped "after installer snapshot recovery"

printf '\n--- failed settings snapshot restore fails recovery cleanly ---\n'
p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
rm -f "$P3_LIB_DIR/.settings.prev"
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
p3_run_cli start
assert_rc "CLI snapshot restore failure exits 1" 1 "$WD_RC"
assert_contains "CLI snapshot restore failure explains" "$(combined_output)" \
    "failed to restore settings snapshot"
assert_not_contains "CLI snapshot failure reports no success" "$(combined_output)" \
    "recovered"
assert_file_exists "CLI snapshot failure keeps transaction" "$P3_LIB_DIR/.transaction"
assert_file_contains "CLI snapshot failure leaves applied settings untouched" \
    "$P3_SETTINGS" 'EGRESS_REGION="DE"'

p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
rm -f "$P3_LIB_DIR/.settings.prev"
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "init snapshot restore failure exits 1" 1 "$WD_RC"
assert_contains "init snapshot restore failure explains" "$(combined_output)" \
    "failed to restore settings snapshot"
assert_not_contains "init snapshot failure reports no success" "$(combined_output)" \
    "recovered"
assert_file_exists "init snapshot failure keeps transaction" "$P3_LIB_DIR/.transaction"

p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
rm -f "$P3_LIB_DIR/.settings.prev"
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
p3_run_install --version 0.1.0
assert_rc "installer snapshot restore failure exits 1" 1 "$WD_RC"
assert_contains "installer snapshot restore failure explains" "$(combined_output)" \
    "failed to restore settings snapshot"
assert_contains "installer snapshot failure reports cannot recover" "$(combined_output)" \
    "cannot recover unfinished update transaction"
assert_not_contains "installer snapshot failure reports no success" "$(combined_output)" \
    "recovered 0.1.0"
assert_file_exists "installer snapshot failure keeps transaction" "$P3_LIB_DIR/.transaction"

printf '\n--- failed backup restore fails recovery cleanly ---\n'
p3_reset_installed_root
p3_make_release 0.2.0 working
p3_run_install --update --version 0.2.0
assert_rc "backup-failure setup update exits 0" 0 "$WD_RC"
p3_stop_service
make_failing_mv
prepare_backup_failure_fixture
PSIPHON_TEST_FAIL_MV="$P3_LIB_DIR/.old.999" PATH="$ROOT/failmv:$PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "CLI backup restore failure exits 1" 1 "$WD_RC"
assert_contains "CLI backup failure explains" "$(combined_output)" \
    "failed to restore backup/version state"
assert_not_contains "CLI backup failure reports no success" "$(combined_output)" \
    "restored 0.2.0"
assert_file_exists "CLI backup failure keeps transaction" "$P3_LIB_DIR/.transaction"
assert_file_exists "CLI backup failure keeps backup" "$P3_LIB_DIR/.old.999/manifest"

p3_reset_installed_root
p3_make_release 0.2.0 working
p3_run_install --update --version 0.2.0
assert_rc "backup-failure init setup update exits 0" 0 "$WD_RC"
p3_stop_service
make_failing_mv_path "$P3_PREFIX/bin/mv"
prepare_backup_failure_fixture
PSIPHON_TEST_FAIL_MV="$P3_LIB_DIR/.old.999" \
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "init backup restore failure exits 1" 1 "$WD_RC"
assert_contains "init backup failure explains" "$(combined_output)" \
    "failed to restore backup/version state"
assert_not_contains "init backup failure reports no success" "$(combined_output)" \
    "recovered unfinished"
assert_file_exists "init backup failure keeps transaction" "$P3_LIB_DIR/.transaction"
assert_file_exists "init backup failure keeps backup" "$P3_LIB_DIR/.old.999/manifest"

p3_reset_installed_root
p3_make_release 0.2.0 working
p3_run_install --update --version 0.2.0
assert_rc "backup-failure installer setup update exits 0" 0 "$WD_RC"
p3_stop_service
make_failing_mv
prepare_backup_failure_fixture
PSIPHON_TEST_FAIL_MV="$P3_LIB_DIR/.old.999" PATH="$ROOT/failmv:$PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.2.0 \
    < /dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "installer backup restore failure exits 1" 1 "$WD_RC"
assert_contains "installer backup failure explains" "$(combined_output)" \
    "failed to restore backup/version state"
assert_not_contains "installer backup failure reports no success" "$(combined_output)" \
    "recovered and restarted"
assert_file_exists "installer backup failure keeps transaction" "$P3_LIB_DIR/.transaction"
assert_file_exists "installer backup failure keeps backup" "$P3_LIB_DIR/.old.999/manifest"

printf '\n--- backup restore refuses rm failure and never nests backup ---\n'
prepare_backup_failure_root
make_failing_rm_path "$ROOT/failrm/rm"
PSIPHON_TEST_FAIL_RM="$P3_LIB_DIR/0.1.0" PATH="$ROOT/failrm:$PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "CLI rm-failed backup restore exits 1" 1 "$WD_RC"
assert_contains "CLI rm-failed backup restore explains" "$(combined_output)" \
    "failed to restore backup/version state"
assert_not_contains "CLI rm-failed backup restore reports no success" "$(combined_output)" \
    "restored 0.2.0"
assert_file_exists "CLI rm-failed restore keeps transaction" "$P3_LIB_DIR/.transaction"
assert_file_exists "CLI rm-failed restore keeps backup" "$P3_LIB_DIR/.old.999/manifest"
assert_file_exists "CLI rm-failed restore keeps target for retry" \
    "$P3_LIB_DIR/0.1.0/half-marker"
assert_path_gone "CLI rm-failed restore did not nest backup" \
    "$P3_LIB_DIR/0.1.0/.old.999"
p3_run_cli start
assert_rc "CLI backup restore succeeds on clean retry" 0 "$WD_RC"
assert_contains "CLI clean retry reports restored version" "$(combined_output)" \
    "restored 0.2.0"
assert_path_gone "CLI clean retry moved backup into target" "$P3_LIB_DIR/.old.999"
assert_path_gone "CLI clean retry consumed half target" "$P3_LIB_DIR/0.1.0/half-marker"
assert_path_gone "CLI clean retry removed transaction" "$P3_LIB_DIR/.transaction"
p3_stop_service

prepare_backup_failure_root
make_noop_rm_path "$ROOT/nooprm/rm"
PSIPHON_TEST_NOOP_RM="$P3_LIB_DIR/0.1.0" PATH="$ROOT/nooprm:$PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "CLI no-op rm backup restore is detected" 1 "$WD_RC"
assert_contains "CLI no-op rm backup restore explains" "$(combined_output)" \
    "failed to restore backup/version state"
assert_file_exists "CLI no-op rm keeps backup" "$P3_LIB_DIR/.old.999/manifest"
assert_file_exists "CLI no-op rm keeps target" "$P3_LIB_DIR/0.1.0/half-marker"
assert_path_gone "CLI no-op rm did not nest backup" "$P3_LIB_DIR/0.1.0/.old.999"
assert_file_exists "CLI no-op rm keeps transaction" "$P3_LIB_DIR/.transaction"

prepare_backup_failure_root
make_failing_rm_path "$P3_PREFIX/bin/rm"
PSIPHON_TEST_FAIL_RM="$P3_LIB_DIR/0.1.0" \
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "init rm-failed backup restore exits 1" 1 "$WD_RC"
assert_contains "init rm-failed backup restore explains" "$(combined_output)" \
    "failed to restore backup/version state"
assert_file_exists "init rm-failed restore keeps transaction" "$P3_LIB_DIR/.transaction"
assert_file_exists "init rm-failed restore keeps backup" "$P3_LIB_DIR/.old.999/manifest"
assert_path_gone "init rm-failed restore did not nest backup" \
    "$P3_LIB_DIR/0.1.0/.old.999"

prepare_backup_failure_root
make_failing_rm_path "$ROOT/failrm/rm"
PSIPHON_TEST_FAIL_RM="$P3_LIB_DIR/0.1.0" PATH="$ROOT/failrm:$PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.2.0 \
    </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "installer rm-failed backup restore exits 1" 1 "$WD_RC"
assert_contains "installer rm-failed backup restore explains" "$(combined_output)" \
    "failed to restore backup/version state"
assert_file_exists "installer rm-failed restore keeps transaction" \
    "$P3_LIB_DIR/.transaction"
assert_file_exists "installer rm-failed restore keeps backup" \
    "$P3_LIB_DIR/.old.999/manifest"
assert_path_gone "installer rm-failed restore did not nest backup" \
    "$P3_LIB_DIR/0.1.0/.old.999"

printf '\n--- automatic rollback keeps backup when target rm fails ---\n'
p3_reset_installed_root
cp "$P3_SETTINGS" "$ROOT/settings.rollback.expected"
install_stable_link_fail_wrapper
make_failing_rm_path "$ROOT/failrm/rm"
PSIPHON_TEST_FAIL_RM="$P3_LIB_DIR/0.1.0" PATH="$ROOT/failrm:$PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.1.0 --force \
    --region DE --socks-port 10999 --no-watchdog \
    </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "automatic rollback rm failure exits 1" 1 "$WD_RC"
assert_contains "automatic rollback rm failure names link failure" "$(combined_output)" \
    "cannot create stable symlinks"
assert_contains "automatic rollback rm failure reports rollback failure" \
    "$(combined_output)" "rollback failed"
assert_not_contains "automatic rollback rm failure reports no rollback success" \
    "$(combined_output)" "rolled back to 0.1.0"
assert_file_exists "automatic rollback rm failure keeps transaction" \
    "$P3_LIB_DIR/.transaction"
assert_file_exists "automatic rollback rm failure keeps settings snapshot" \
    "$P3_LIB_DIR/.settings.prev"
assert_files_equal "automatic rollback rm failure restored settings bytes" \
    "$ROOT/settings.rollback.expected" "$P3_SETTINGS"
_rollback_backup=""
for _bd in "$P3_LIB_DIR"/.old.*; do
    if [ -d "$_bd" ]; then
        _rollback_backup=$_bd
    fi
done
if [ -n "$_rollback_backup" ] && [ -f "$_rollback_backup/manifest" ]; then
    pass "automatic rollback rm failure keeps backup directory"
else
    fail "automatic rollback rm failure keeps backup directory"
fi
_nested_old=0
for _nd in "$P3_LIB_DIR/0.1.0"/.old.*; do
    if [ -e "$_nd" ]; then
        _nested_old=1
    fi
done
assert_eq "automatic rollback rm failure did not nest backup in target" 0 "$_nested_old"
rm -f "$P3_MOCKBIN/ln" "$ROOT/failrm/rm"
p3_run_install --version 0.1.0
assert_rc "automatic rollback state recovers on clean retry" 0 "$WD_RC"
assert_contains "clean retry after failed rollback reports recovery" \
    "$(combined_output)" "recovered and restarted 0.1.0"
assert_path_gone "clean retry after failed rollback removed transaction" \
    "$P3_LIB_DIR/.transaction"
assert_path_gone "clean retry after failed rollback removed snapshot" \
    "$P3_LIB_DIR/.settings.prev"
assert_files_equal "clean retry after failed rollback preserved settings" \
    "$ROOT/settings.rollback.expected" "$P3_SETTINGS"
assert_service_running "after retry of failed automatic rollback"
p3_assert_no_temp_leftovers "after retry of failed automatic rollback"
p3_stop_service

printf '\n--- transaction removal failure fails recovery and keeps snapshot ---\n'
p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
make_failing_rm_path "$ROOT/failrm/rm"
PSIPHON_TEST_FAIL_RM="$P3_LIB_DIR/.transaction" PATH="$ROOT/failrm:$PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "CLI transaction rm failure exits 1" 1 "$WD_RC"
assert_contains "CLI transaction rm failure explains" "$(combined_output)" \
    "cannot finalize recovered transaction"
assert_not_contains "CLI transaction rm failure reports no recovery success" \
    "$(combined_output)" "recovered unfinished"
assert_file_exists "CLI transaction rm failure keeps transaction" \
    "$P3_LIB_DIR/.transaction"
assert_file_exists "CLI transaction rm failure keeps snapshot" \
    "$P3_LIB_DIR/.settings.prev"
assert_files_equal "CLI transaction rm failure already restored settings" \
    "$ROOT/settings.previous" "$P3_SETTINGS"
p3_run_cli start
assert_rc "CLI transaction removal retry succeeds" 0 "$WD_RC"
assert_path_gone "CLI retry removes transaction" "$P3_LIB_DIR/.transaction"
assert_path_gone "CLI retry removes snapshot" "$P3_LIB_DIR/.settings.prev"
assert_files_equal "CLI retry keeps restored settings" \
    "$ROOT/settings.previous" "$P3_SETTINGS"
assert_service_running "after CLI transaction removal retry"
p3_stop_service

p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
make_failing_rm_path "$P3_PREFIX/bin/rm"
PSIPHON_TEST_FAIL_RM="$P3_LIB_DIR/.transaction" \
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "init transaction rm failure exits 1" 1 "$WD_RC"
assert_contains "init transaction rm failure explains" "$(combined_output)" \
    "cannot finalize recovered transaction"
assert_not_contains "init transaction rm failure reports no recovery success" \
    "$(combined_output)" "recovered unfinished"
assert_file_exists "init transaction rm failure keeps transaction" \
    "$P3_LIB_DIR/.transaction"
assert_file_exists "init transaction rm failure keeps snapshot" \
    "$P3_LIB_DIR/.settings.prev"
rm -f "$P3_PREFIX/bin/rm"
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "init transaction removal retry succeeds" 0 "$WD_RC"
assert_path_gone "init retry removes transaction" "$P3_LIB_DIR/.transaction"
assert_path_gone "init retry removes snapshot" "$P3_LIB_DIR/.settings.prev"
assert_files_equal "init retry keeps restored settings" \
    "$ROOT/settings.previous" "$P3_SETTINGS"
assert_service_running "after init transaction removal retry"
p3_stop_service

p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
make_failing_rm_path "$ROOT/failrm/rm"
PSIPHON_TEST_FAIL_RM="$P3_LIB_DIR/.transaction" PATH="$ROOT/failrm:$PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.1.0 \
    </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "installer transaction rm failure exits 1" 1 "$WD_RC"
assert_contains "installer transaction rm failure explains" "$(combined_output)" \
    "cannot finalize recovered transaction"
assert_contains "installer transaction rm failure aborts recovery" "$(combined_output)" \
    "cannot recover unfinished update transaction"
assert_file_exists "installer transaction rm failure keeps transaction" \
    "$P3_LIB_DIR/.transaction"
assert_file_exists "installer transaction rm failure keeps snapshot" \
    "$P3_LIB_DIR/.settings.prev"
p3_run_install --version 0.1.0
assert_rc "installer transaction removal retry succeeds" 0 "$WD_RC"
assert_path_gone "installer retry removes transaction" "$P3_LIB_DIR/.transaction"
assert_path_gone "installer retry removes snapshot" "$P3_LIB_DIR/.settings.prev"
assert_files_equal "installer retry keeps restored settings" \
    "$ROOT/settings.previous" "$P3_SETTINGS"
p3_assert_no_temp_leftovers "after installer transaction removal retry"

printf '\n--- SIGKILL between transaction and snapshot cleanup is idempotent ---\n'
p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
make_kill_after_rm_path "$ROOT/failrm/rm"
PSIPHON_TEST_KILL_RM="$P3_LIB_DIR/.transaction" PATH="$ROOT/failrm:$PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_ne "CLI killed between finalization ops exits nonzero" 0 "$WD_RC"
assert_path_gone "CLI transaction gone before kill window" "$P3_LIB_DIR/.transaction"
assert_file_exists "CLI snapshot left at kill window" "$P3_LIB_DIR/.settings.prev"
assert_files_equal "CLI settings restored before kill window" \
    "$ROOT/settings.previous" "$P3_SETTINGS"
p3_run_cli start
assert_rc "CLI restart after finalization kill succeeds" 0 "$WD_RC"
assert_path_gone "CLI restart cleans orphan snapshot" "$P3_LIB_DIR/.settings.prev"
assert_path_gone "CLI restart leaves no transaction" "$P3_LIB_DIR/.transaction"
assert_service_running "after CLI finalization kill restart"
p3_stop_service

p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
make_kill_after_rm_path "$P3_PREFIX/bin/rm"
PSIPHON_TEST_KILL_RM="$P3_LIB_DIR/.transaction" \
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_ne "init killed between finalization ops exits nonzero" 0 "$WD_RC"
assert_path_gone "init transaction gone before kill window" "$P3_LIB_DIR/.transaction"
assert_file_exists "init snapshot left at kill window" "$P3_LIB_DIR/.settings.prev"
rm -f "$P3_PREFIX/bin/rm"
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" start </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "init restart after finalization kill succeeds" 0 "$WD_RC"
assert_path_gone "init restart cleans orphan snapshot" "$P3_LIB_DIR/.settings.prev"
assert_path_gone "init restart leaves no transaction" "$P3_LIB_DIR/.transaction"
assert_service_running "after init finalization kill restart"
p3_stop_service

p3_reset_installed_root
p3_stop_service
prepare_snapshot_fixture
write_transaction_fixture update activating 0.1.0 0.9.0 "" 0 1
make_kill_after_rm_path "$ROOT/failrm/rm"
PSIPHON_TEST_KILL_RM="$P3_LIB_DIR/.transaction" PATH="$ROOT/failrm:$PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.1.0 \
    </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_ne "installer killed between finalization ops exits nonzero" 0 "$WD_RC"
assert_path_gone "installer transaction gone before kill window" \
    "$P3_LIB_DIR/.transaction"
assert_file_exists "installer snapshot left at kill window" \
    "$P3_LIB_DIR/.settings.prev"
p3_run_install --version 0.1.0
assert_rc "installer rerun after finalization kill succeeds" 0 "$WD_RC"
assert_path_gone "installer rerun cleans orphan snapshot" "$P3_LIB_DIR/.settings.prev"
assert_path_gone "installer rerun leaves no transaction" "$P3_LIB_DIR/.transaction"
assert_files_equal "installer rerun keeps restored settings" \
    "$ROOT/settings.previous" "$P3_SETTINGS"
p3_assert_no_temp_leftovers "after installer finalization kill recovery"

printf '\n--- automatic rollback finalization failure/kill is idempotent ---\n'
p3_reset_installed_root
cp "$P3_SETTINGS" "$ROOT/settings.auto.finalize"
install_stable_link_fail_wrapper
make_failing_rm_path "$ROOT/failrm/rm"
PSIPHON_TEST_FAIL_RM="$P3_LIB_DIR/.transaction" PATH="$ROOT/failrm:$PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.1.0 --force \
    --region DE --socks-port 10999 --no-watchdog \
    </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_rc "automatic rollback txn rm failure exits 1" 1 "$WD_RC"
assert_contains "automatic rollback txn rm failure explains" "$(combined_output)" \
    "cannot finalize rollback"
assert_contains "automatic rollback txn rm failure reports rollback failure" \
    "$(combined_output)" "rollback failed"
assert_not_contains "automatic rollback txn rm failure reports no rollback success" \
    "$(combined_output)" "rolled back to 0.1.0"
assert_file_exists "automatic rollback txn rm failure keeps transaction" \
    "$P3_LIB_DIR/.transaction"
assert_file_exists "automatic rollback txn rm failure keeps snapshot" \
    "$P3_LIB_DIR/.settings.prev"
assert_files_equal "automatic rollback txn rm failure restored settings" \
    "$ROOT/settings.auto.finalize" "$P3_SETTINGS"
rm -f "$P3_MOCKBIN/ln" "$ROOT/failrm/rm"
p3_run_install --version 0.1.0
assert_rc "automatic rollback txn failure clean retry exits 0" 0 "$WD_RC"
assert_path_gone "automatic rollback txn retry removes transaction" \
    "$P3_LIB_DIR/.transaction"
assert_path_gone "automatic rollback txn retry removes snapshot" \
    "$P3_LIB_DIR/.settings.prev"
assert_service_running "after automatic rollback txn retry"
p3_stop_service

p3_reset_installed_root
cp "$P3_SETTINGS" "$ROOT/settings.auto.kill"
install_stable_link_fail_wrapper
make_kill_after_rm_path "$ROOT/failrm/rm"
PSIPHON_TEST_KILL_RM="$P3_LIB_DIR/.transaction" PATH="$ROOT/failrm:$PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.1.0 --force \
    --region DE --socks-port 10999 --no-watchdog \
    </dev/null >"$ROOT/out" 2>"$ROOT/err"
WD_RC=$?
assert_ne "automatic rollback finalization SIGKILL exits nonzero" 0 "$WD_RC"
assert_path_gone "automatic rollback transaction gone at kill window" \
    "$P3_LIB_DIR/.transaction"
assert_file_exists "automatic rollback snapshot left at kill window" \
    "$P3_LIB_DIR/.settings.prev"
assert_files_equal "automatic rollback settings restored at kill window" \
    "$ROOT/settings.auto.kill" "$P3_SETTINGS"
assert_service_running "automatic rollback service restored before kill window"
rm -f "$P3_MOCKBIN/ln"
p3_run_install --version 0.1.0
assert_rc "automatic rollback kill clean retry exits 0" 0 "$WD_RC"
assert_path_gone "automatic rollback kill retry cleans snapshot" \
    "$P3_LIB_DIR/.settings.prev"
assert_path_gone "automatic rollback kill retry leaves no transaction" \
    "$P3_LIB_DIR/.transaction"
p3_assert_no_temp_leftovers "after automatic rollback kill recovery"
assert_service_running "after automatic rollback kill recovery"

finish_tests
