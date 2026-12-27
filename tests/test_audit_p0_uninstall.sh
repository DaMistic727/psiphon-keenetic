#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression suite for Audit Stage 01: A-01, A-14, A-60, A-74.
#
# Verifies:
# - A-01: Package-wide operations (uninstall/remove/update/rollback) are refused
#   with exit 2 when invoked with -i <named-instance>, before modifying or
#   stopping anything.
# - A-14: instance delete checks instance existence, aborts if stop fails (never
#   swallows stop failure), and preserves instance files/runtime on stop error.
# - A-60: instance delete --keep-config archives settings & datastore outside
#   active instances/ so the deleted profile leaves instance list and autostart
#   and does not collide with future creation or silently reuse old datastore.
# - A-74: Package-wide uninstall/remove --keep-config (CLI and standalone
#   uninstall.sh) refuses with exit 2 before stopping or deleting anything when
#   named instances exist, and succeeds when only default exists (even with an
#   empty instances/ directory).

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

run_standalone_un() {
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        "$TEST_SHELL_BIN" "$REPO_DIR/uninstall.sh" "$@" \
        < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

prepare_two_instances() {
    p3_root_new
    p3_make_release 0.4.0 working
    p3_set_latest 0.4.0
    p3_run_install --version 0.4.0
    if [ "$WD_RC" -ne 0 ]; then
        echo "prepare_two_instances: baseline install failed rc=$WD_RC" >&2
        exit 1
    fi
    printf 'default-sentinel\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_SETTINGS" "$ROOT/def.settings.expected"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/def.data.expected"

    p3_run_cli instance create test --socks-port 10820 --region DE
    if [ "$WD_RC" -ne 0 ]; then
        echo "prepare_two_instances: instance create test failed rc=$WD_RC" >&2
        exit 1
    fi
    printf 'test-sentinel\n' > "$P3_PREFIX/var/lib/psiphon/instances/test/data/sentinel.txt"
    cp "$P3_PREFIX/etc/psiphon/instances/test/settings.conf" "$ROOT/test.settings.expected"
    cp "$P3_PREFIX/var/lib/psiphon/instances/test/data/sentinel.txt" "$ROOT/test.data.expected"

    p3_run_cli -i test start
    if [ "$WD_RC" -ne 0 ]; then
        echo "prepare_two_instances: start test failed rc=$WD_RC" >&2
        exit 1
    fi
    DEF_SUP=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    TEST_SUP=$(p3_pid_from_file "$ROOT/tmp/psiphon/instances/test/run/supervisor.pid")
    p3_prepare_cli_copy || exit 1
}

assert_both_intact() {
    _abi_desc=$1
    assert_files_equal "$_abi_desc: default settings intact" \
        "$ROOT/def.settings.expected" "$P3_SETTINGS"
    assert_files_equal "$_abi_desc: default data intact" \
        "$ROOT/def.data.expected" "$P3_DATA_DIR/sentinel.txt"
    assert_files_equal "$_abi_desc: test settings intact" \
        "$ROOT/test.settings.expected" "$P3_PREFIX/etc/psiphon/instances/test/settings.conf"
    assert_files_equal "$_abi_desc: test data intact" \
        "$ROOT/test.data.expected" "$P3_PREFIX/var/lib/psiphon/instances/test/data/sentinel.txt"
    assert_eq "$_abi_desc: default supervisor PID intact" "$DEF_SUP" \
        "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
    assert_eq "$_abi_desc: test supervisor PID intact" "$TEST_SUP" \
        "$(p3_pid_from_file "$ROOT/tmp/psiphon/instances/test/run/supervisor.pid")"
    if test_pid_alive "$DEF_SUP" && test_pid_alive "$TEST_SUP"; then
        pass "$_abi_desc: both supervisors remain alive"
    else
        fail "$_abi_desc: both supervisors remain alive (def=$DEF_SUP test=$TEST_SUP)"
    fi
}

# ---------------------------------------------------------------------------
# A-01: Named instance context rejects package-wide commands with exit 2
# ---------------------------------------------------------------------------
printf '\n--- A-01: named instance rejects package-wide uninstall/remove/update/rollback ---\n'
prepare_two_instances

p3_run_cli -i test uninstall --yes --keep-config
assert_rc "A-01: -i test uninstall --yes --keep-config exits 2" 2 "$WD_RC"
assert_both_intact "A-01 after -i test uninstall --keep-config"

p3_run_cli -i test uninstall --yes
assert_rc "A-01: -i test uninstall --yes exits 2" 2 "$WD_RC"
assert_both_intact "A-01 after -i test uninstall"

p3_run_cli -i test remove --yes
assert_rc "A-01: -i test remove --yes exits 2" 2 "$WD_RC"
assert_both_intact "A-01 after -i test remove"

p3_run_cli -i test update --check
assert_rc "A-01: -i test update --check exits 2" 2 "$WD_RC"
assert_both_intact "A-01 after -i test update"

p3_run_cli -i test rollback
assert_rc "A-01: -i test rollback exits 2" 2 "$WD_RC"
assert_both_intact "A-01 after -i test rollback"

# ---------------------------------------------------------------------------
# A-74: Package-wide uninstall --keep-config preserves ALL profiles cleanly
# ---------------------------------------------------------------------------
printf '\n--- A-74: package uninstall --keep-config preserves default, named, and archived profiles ---\n'
# Create a second named instance and archive it so .saved-instances/ is also tested
p3_run_cli instance create arch --socks-port 10830 --region NL
assert_rc "A-74 prep: instance create arch exits 0" 0 "$WD_RC"
printf 'arch-sentinel\n' > "$P3_PREFIX/var/lib/psiphon/instances/arch/data/sentinel.txt"
cp "$P3_PREFIX/etc/psiphon/instances/arch/settings.conf" "$ROOT/arch.settings.expected"
cp "$P3_PREFIX/var/lib/psiphon/instances/arch/data/sentinel.txt" "$ROOT/arch.data.expected"
p3_run_cli instance delete arch --yes --keep-config
assert_rc "A-74 prep: archive arch via instance delete --keep-config exits 0" 0 "$WD_RC"

# Unsafe symlink inside instances/ must still fail closed before stopping anything!
ln -s "/tmp/nonexistent-target" "$P3_PREFIX/etc/psiphon/instances/badlink"
p3_run_cli uninstall --yes --keep-config
assert_rc "A-74 safety: CLI uninstall --keep-config refuses unsafe symlink inside instances/" 2 "$WD_RC"
assert_both_intact "A-74 safety after CLI symlink refusal"
run_standalone_un --yes --keep-config
assert_rc "A-74 safety: standalone uninstall.sh --keep-config refuses unsafe symlink inside instances/" 2 "$WD_RC"
assert_both_intact "A-74 safety after standalone symlink refusal"
rm -f "$P3_PREFIX/etc/psiphon/instances/badlink"

# Standalone uninstall.sh --yes --keep-config MUST succeed and preserve default + test + arch!
run_standalone_un --yes --keep-config
assert_rc "A-74: standalone uninstall.sh --yes --keep-config preserves all profiles (rc 0)" 0 "$WD_RC"
assert_path_gone "A-74 (standalone): /opt/bin/psiphon removed" "$P3_PREFIX/bin/psiphon"
assert_path_gone "A-74 (standalone): /opt/lib/psiphon removed" "$P3_LIB_DIR"
assert_path_gone "A-74 (standalone): default generated psiphon.config removed" "$P3_PREFIX/etc/psiphon/psiphon.config"
assert_path_gone "A-74 (standalone): test generated psiphon.config removed" "$P3_PREFIX/etc/psiphon/instances/test/psiphon.config"
assert_path_gone "A-74 (standalone): /tmp/psiphon runtime removed" "$ROOT/tmp/psiphon"
assert_files_equal "A-74 (standalone): default settings preserved" "$ROOT/def.settings.expected" "$P3_SETTINGS"
assert_files_equal "A-74 (standalone): default data preserved" "$ROOT/def.data.expected" "$P3_DATA_DIR/sentinel.txt"
assert_files_equal "A-74 (standalone): named test settings preserved" \
    "$ROOT/test.settings.expected" "$P3_PREFIX/etc/psiphon/instances/test/settings.conf"
assert_files_equal "A-74 (standalone): named test data preserved" \
    "$ROOT/test.data.expected" "$P3_PREFIX/var/lib/psiphon/instances/test/data/sentinel.txt"
assert_files_equal "A-74 (standalone): archived arch settings preserved" \
    "$ROOT/arch.settings.expected" "$P3_PREFIX/etc/psiphon/.saved-instances/arch/settings.conf"
assert_files_equal "A-74 (standalone): archived arch data preserved" \
    "$ROOT/arch.data.expected" "$P3_PREFIX/var/lib/psiphon/.saved-instances/arch/data/sentinel.txt"

# Reinstall after --keep-config MUST preserve all profiles and allow starting 'test' immediately!
p3_run_install --version 0.4.0
assert_rc "A-74 reinstall: install 0.4.0 over preserved multi-profile root exits 0" 0 "$WD_RC"
p3_prepare_cli_copy || exit 1
p3_run_cli instance list
assert_rc "A-74 reinstall: instance list exits 0" 0 "$WD_RC"
assert_file_contains "A-74 reinstall: named instance test still listed after reinstall" "$ROOT/out" "test"
p3_run_cli -i test start
assert_rc "A-74 reinstall: preserved instance test starts cleanly after reinstall" 0 "$WD_RC"
assert_files_equal "A-74 reinstall: test settings intact" \
    "$ROOT/test.settings.expected" "$P3_PREFIX/etc/psiphon/instances/test/settings.conf"
assert_files_equal "A-74 reinstall: test data intact" \
    "$ROOT/test.data.expected" "$P3_PREFIX/var/lib/psiphon/instances/test/data/sentinel.txt"

# CLI uninstall --yes --keep-config MUST also succeed and preserve all profiles!
p3_run_cli uninstall --yes --keep-config
assert_rc "A-74: CLI uninstall --yes --keep-config preserves all profiles (rc 0)" 0 "$WD_RC"
assert_path_gone "A-74 (CLI): /opt/bin/psiphon removed" "$P3_PREFIX/bin/psiphon"
assert_path_gone "A-74 (CLI): default generated psiphon.config removed" "$P3_PREFIX/etc/psiphon/psiphon.config"
assert_path_gone "A-74 (CLI): test generated psiphon.config removed" "$P3_PREFIX/etc/psiphon/instances/test/psiphon.config"
assert_files_equal "A-74 (CLI): default settings preserved" "$ROOT/def.settings.expected" "$P3_SETTINGS"
assert_files_equal "A-74 (CLI): default data preserved" "$ROOT/def.data.expected" "$P3_DATA_DIR/sentinel.txt"
assert_files_equal "A-74 (CLI): named test settings preserved" \
    "$ROOT/test.settings.expected" "$P3_PREFIX/etc/psiphon/instances/test/settings.conf"
assert_files_equal "A-74 (CLI): named test data preserved" \
    "$ROOT/test.data.expected" "$P3_PREFIX/var/lib/psiphon/instances/test/data/sentinel.txt"
assert_files_equal "A-74 (CLI): archived arch settings preserved" \
    "$ROOT/arch.settings.expected" "$P3_PREFIX/etc/psiphon/.saved-instances/arch/settings.conf"
assert_files_equal "A-74 (CLI): archived arch data preserved" \
    "$ROOT/arch.data.expected" "$P3_PREFIX/var/lib/psiphon/.saved-instances/arch/data/sentinel.txt"

# Re-prepare fresh two-instance environment for A-14 and A-60 tests below
prepare_two_instances

# ---------------------------------------------------------------------------
# A-14: instance delete rejects missing instance and aborts on stop failure
# ---------------------------------------------------------------------------
printf '\n--- A-14: instance delete checks existence and fails closed on stop error ---\n'
p3_run_cli instance delete nonexistent --yes
assert_rc "A-14: instance delete nonexistent exits 2" 2 "$WD_RC"
assert_both_intact "A-14 after nonexistent delete"

# Simulate S99psiphon stop failure for 'test' by wrapping the init symlink target
_orig_init_target=$(readlink "$P3_INIT")
cat > "$ROOT/failing-init" <<'EOF'
#!/bin/sh
echo "mock stop failure" >&2
exit 1
EOF
chmod 755 "$ROOT/failing-init"
ln -sf "$ROOT/failing-init" "$P3_INIT"

p3_run_cli instance delete test --yes
assert_ne "A-14: instance delete fails when stop fails" "0" "$WD_RC"
assert_file_not_contains "A-14: failed delete does not print deleted" "$ROOT/out" "deleted instance"
assert_both_intact "A-14 after stop failure"

# Restore real init symlink
ln -sf "$_orig_init_target" "$P3_INIT"

# ---------------------------------------------------------------------------
# A-60: instance delete --keep-config removes profile from active registry/autostart
# ---------------------------------------------------------------------------
printf '\n--- A-60: instance delete --keep-config archives config/data outside active registry ---\n'
p3_run_cli instance delete test --yes --keep-config
assert_rc "A-60: instance delete test --yes --keep-config exits 0" 0 "$WD_RC"
if wait_pid_gone "$TEST_SUP" 80; then
    pass "A-60: test supervisor stopped"
else
    fail "A-60: test supervisor still alive ($TEST_SUP)"
fi
assert_path_gone "A-60: active instances/test config dir removed" "$P3_PREFIX/etc/psiphon/instances/test"
assert_path_gone "A-60: active instances/test data dir removed" "$P3_PREFIX/var/lib/psiphon/instances/test"
assert_path_gone "A-60: instances/test runtime dir removed" "$ROOT/tmp/psiphon/instances/test"
assert_file_exists "A-60: archived settings.conf exists in .saved-instances" \
    "$P3_PREFIX/etc/psiphon/.saved-instances/test/settings.conf"
assert_files_equal "A-60: archived settings bytes match original" \
    "$ROOT/test.settings.expected" "$P3_PREFIX/etc/psiphon/.saved-instances/test/settings.conf"
assert_path_gone "A-60: generated psiphon.config stripped from archive" \
    "$P3_PREFIX/etc/psiphon/.saved-instances/test/psiphon.config"
assert_file_exists "A-60: archived datastore preserved in .saved-instances" \
    "$P3_PREFIX/var/lib/psiphon/.saved-instances/test/data/sentinel.txt"
assert_files_equal "A-60: archived datastore sentinel intact" \
    "$ROOT/test.data.expected" "$P3_PREFIX/var/lib/psiphon/.saved-instances/test/data/sentinel.txt"

# Deleted profile must not appear in instance list
p3_run_cli instance list
assert_rc "A-60: instance list exits 0" 0 "$WD_RC"
assert_file_not_contains "A-60: deleted test absent from instance list" "$ROOT/out" "test"

# Global S99 start must NOT revive deleted test
PSIPHON_ROOT="$ROOT" PSIPHON_MANUAL_START=1 "$P3_INIT" start > "$ROOT/init_start.out" 2> "$ROOT/init_start.err"
assert_rc "A-60: global S99 start exits 0" 0 "$?"
assert_path_gone "A-60: deleted test not restarted by S99" "$ROOT/tmp/psiphon/instances/test/run/supervisor.pid"

# Re-creating 'test' succeeds cleanly and does NOT reuse old datastore sentinel
p3_run_cli instance create test --socks-port 10820 --region FR
assert_rc "A-60: re-creating test after --keep-config delete succeeds" 0 "$WD_RC"
assert_path_gone "A-60: fresh test does not inherit archived datastore sentinel" \
    "$P3_PREFIX/var/lib/psiphon/instances/test/data/sentinel.txt"

# Deleting again with --keep-config when archive already exists refuses without overwriting
p3_run_cli instance delete test --yes --keep-config
assert_ne "A-60: second --keep-config delete refuses overwriting existing archive" "0" "$WD_RC"
assert_file_exists "A-60: active test preserved when archive collision refused" \
    "$P3_PREFIX/etc/psiphon/instances/test/settings.conf"
assert_files_equal "A-60: original archived settings still intact" \
    "$ROOT/test.settings.expected" "$P3_PREFIX/etc/psiphon/.saved-instances/test/settings.conf"

# Clean up test and archive, then verify A-74 succeeds with empty instances/ dir
p3_run_cli instance delete test --yes
assert_rc "A-74 prep: delete fresh test exits 0" 0 "$WD_RC"
rm -rf "$P3_PREFIX/etc/psiphon/.saved-instances" "$P3_PREFIX/var/lib/psiphon/.saved-instances"
mkdir -p "$P3_PREFIX/etc/psiphon/instances" "$P3_PREFIX/var/lib/psiphon/instances"

p3_run_cli uninstall --yes --keep-config
assert_rc "A-74: CLI uninstall --yes --keep-config succeeds with empty instances dir" 0 "$WD_RC"
assert_files_equal "A-74: default settings preserved" "$ROOT/def.settings.expected" "$P3_SETTINGS"
assert_files_equal "A-74: default data preserved" "$ROOT/def.data.expected" "$P3_DATA_DIR/sentinel.txt"

finish_tests
