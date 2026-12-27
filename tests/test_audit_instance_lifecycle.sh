#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 07 audit findings:
# - A-16: psiphon -i <nonexistent> config set (or any command) fails closed without creating partial profile
# - A-17: instance create stages settings in hidden temp dir and publishes atomically after validation
# - A-51: PSIPHON_INSTANCE env var is validated by cli_valid_instance_name before path construction

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

# ---------------------------------------------------------------------------
# Baseline install
# ---------------------------------------------------------------------------
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0 --no-watchdog
assert_rc "Stage 07 prep: install 0.4.0 exits 0" 0 "$WD_RC"
p3_stop_service

# ---------------------------------------------------------------------------
# A-51: PSIPHON_INSTANCE env var validation before path construction
# ---------------------------------------------------------------------------
printf '\n--- A-51: invalid PSIPHON_INSTANCE rejected before path/file creation ---\n'

for _bad_env in "INVALID" "../escape" "all" "current" "tmp" "instances" "-lead" "_lead" ".dot" "a_very_long_instance_name_over_24_chars"; do
    PSIPHON_ROOT="$ROOT" PSIPHON_INSTANCE="$_bad_env" \
        PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        "$TEST_SHELL_BIN" "$P3_CLI_PATH" config set WATCHDOG_PROFILE ai \
        </dev/null >"$ROOT/out" 2>"$ROOT/err"
    _rc=$?
    assert_rc "A-51: PSIPHON_INSTANCE='$_bad_env' exits 2" 2 "$_rc"
    assert_file_absent "A-51: no settings dir created for '$_bad_env'" \
        "$P3_PREFIX/etc/psiphon/instances/$_bad_env"
    assert_file_absent "A-51: no runtime dir created for '$_bad_env'" \
        "$ROOT/tmp/psiphon/instances/$_bad_env"
done

# ---------------------------------------------------------------------------
# A-16: nonexistent named instance via -i or PSIPHON_INSTANCE rejected
# ---------------------------------------------------------------------------
printf '\n--- A-16: nonexistent named instance rejected without creating files ---\n'

p3_run_cli -i ghost config set WATCHDOG_PROFILE ai
assert_rc "A-16: -i ghost config set exits 2" 2 "$WD_RC"
assert_file_absent "A-16: ghost settings dir not created" \
    "$P3_PREFIX/etc/psiphon/instances/ghost"
assert_file_absent "A-16: ghost runtime dir not created" \
    "$ROOT/tmp/psiphon/instances/ghost"

PSIPHON_ROOT="$ROOT" PSIPHON_INSTANCE="ghost" \
    PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" status \
    </dev/null >"$ROOT/out" 2>"$ROOT/err"
assert_rc "A-16: PSIPHON_INSTANCE=ghost status exits 2" 2 "$?"
assert_file_absent "A-16: ghost runtime dir still absent after status" \
    "$ROOT/tmp/psiphon/instances/ghost"

# Symlink settings.conf for an instance must also be rejected
mkdir -p "$P3_PREFIX/etc/psiphon/instances/symghost"
ln -sf "$P3_SETTINGS" "$P3_PREFIX/etc/psiphon/instances/symghost/settings.conf"
p3_run_cli -i symghost config set WATCHDOG_PROFILE ai
assert_rc "A-16: symlink settings.conf instance rejected (exit 2)" 2 "$WD_RC"
rm -rf "$P3_PREFIX/etc/psiphon/instances/symghost"

# Ensure ghost does not appear in instance list
p3_run_cli instance list
assert_rc "A-16: instance list exits 0" 0 "$WD_RC"
assert_not_contains "A-16: ghost not in instance list" "$(cat "$ROOT/out")" "ghost"

# ---------------------------------------------------------------------------
# A-17: atomic staging & publication in instance create
# ---------------------------------------------------------------------------
printf '\n--- A-17: failed instance create leaves no partial dir or data dir ---\n'

# Failure during validation (e.g., all REGION_POOL countries excluded by DENY_REGIONS)
# must not leave partial etc/psiphon/instances/badpool or var/lib/psiphon/instances/badpool
p3_run_cli instance create badpool --socks-port 10825 --region RU,BY
assert_ne "A-17: invalid pool instance create fails" "0" "$WD_RC"
assert_file_absent "A-17: badpool etc dir not published" \
    "$P3_PREFIX/etc/psiphon/instances/badpool"
assert_file_absent "A-17: badpool var dir not created" \
    "$P3_PREFIX/var/lib/psiphon/instances/badpool"

# Failure during mv (simulated by wrapper blocking mv into instances/failmv) leaves
# neither published directory nor leftover .create.* staging dir or data dir.
_failmv_bin="$ROOT/failmv_bin"
mkdir -p "$_failmv_bin"
cat > "$_failmv_bin/mv" <<'EOF'
#!/bin/sh
for _a in "$@"; do
    case "$_a" in
        */etc/psiphon/instances/failmv)
            echo "simulated mv failure" >&2
            exit 1
            ;;
    esac
done
exec /bin/mv "$@"
EOF
chmod 755 "$_failmv_bin/mv"

PSIPHON_ROOT="$ROOT" PATH="$_failmv_bin:$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" instance create failmv --socks-port 10826 --region DE \
    </dev/null >"$ROOT/out" 2>"$ROOT/err"
assert_ne "A-17: instance create fails when atomic publish mv fails" "0" "$?"
assert_file_absent "A-17: failmv etc dir not published after mv failure" \
    "$P3_PREFIX/etc/psiphon/instances/failmv"
assert_file_absent "A-17: failmv data dir cleaned up after mv failure" \
    "$P3_PREFIX/var/lib/psiphon/instances/failmv"
_leftover_stage=$(find "$P3_PREFIX/etc/psiphon/instances" -maxdepth 1 -name '.create.*' 2>/dev/null || true)
assert_eq "A-17: no .create.* staging dir left behind" "" "$_leftover_stage"

# Clean retry after failure succeeds
p3_run_cli instance create failmv --socks-port 10826 --region DE
assert_rc "A-17: retry instance create failmv succeeds" 0 "$WD_RC"
assert_file_exists "A-17: failmv settings.conf published" \
    "$P3_PREFIX/etc/psiphon/instances/failmv/settings.conf"
assert_file_exists "A-17: failmv data dir created" \
    "$P3_PREFIX/var/lib/psiphon/instances/failmv/data"
_leftover_stage=$(find "$P3_PREFIX/etc/psiphon/instances" -maxdepth 1 -name '.create.*' 2>/dev/null || true)
assert_eq "A-17: no .create.* staging dir left after success" "" "$_leftover_stage"

finish_tests
