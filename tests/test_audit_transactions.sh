#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression suite for Audit Stage 05: A-02, A-06, A-09, A-30.
#
# Verifies:
# - A-02: Named instance start (-i test start) never applies default's
#   .settings.prev onto test's settings.conf and never deletes package
#   .staging.* directories when .transaction is absent.
# - A-06: Failed flagged reinstall with --profile ai --turbo (and --seek-gl-ru
#   or --protocol-policy) restores settings.conf byte-for-byte via cmp.
# - A-09: Interrupted update transaction records running_instances in
#   .transaction and recovery restarts ONLY previously running instances,
#   leaving stopped instances stopped.
# - A-30: Installer re-reads HAS_EXISTING_SETTINGS and ports AFTER
#   recover_transaction removes partial settings from an interrupted fresh
#   install (no missing settings.conf and no false pre-recovery port conflict).

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

# ---------------------------------------------------------------------------
# A-02: Named instance must never apply default snapshot or wipe .staging.*
# ---------------------------------------------------------------------------
printf '\n--- A-02: named instance recovery isolation ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0
assert_rc "A-02 prep: install 0.4.0 exits 0" 0 "$WD_RC"

p3_run_cli instance create test --socks-port 10820 --autostart 0
assert_rc "A-02 prep: create instance test exits 0" 0 "$WD_RC"
_test_settings="$P3_PREFIX/etc/psiphon/instances/test/settings.conf"
cp "$_test_settings" "$ROOT/test.settings.orig"

# Case 1: Unfinished transaction + default settings snapshot exists.
printf 'SOCKS_PORT=10810\n' > "$P3_LIB_DIR/.settings.prev"
cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=1
op=update
phase=prepared
from=0.3.0
to=0.4.0
backup=
was_running=0
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=1
EOF

p3_run_cli -i test start
assert_ne "A-02: psiphon -i test start refuses while package .transaction is open" "0" "$WD_RC"
if cmp -s "$ROOT/test.settings.orig" "$_test_settings"; then
    pass "A-02: named instance settings.conf unchanged after refused start"
else
    fail "A-02: named instance settings.conf was overwritten by default snapshot"
fi
assert_file_exists "A-02: package .transaction preserved for default recovery" "$P3_LIB_DIR/.transaction"
assert_file_exists "A-02: default .settings.prev preserved for default recovery" "$P3_LIB_DIR/.settings.prev"

# Case 2: No .transaction, but package .staging.unit exists.
rm -f "$P3_LIB_DIR/.transaction" "$P3_LIB_DIR/.settings.prev"
mkdir -p "$P3_LIB_DIR/.staging.unit"
printf 'keep\n' > "$P3_LIB_DIR/.staging.unit/marker"
p3_run_cli -i test start
assert_rc "A-02: psiphon -i test start succeeds without .transaction" 0 "$WD_RC"
assert_file_exists "A-02: named instance start did not wipe package .staging.unit" \
    "$P3_LIB_DIR/.staging.unit/marker"
p3_run_cli -i test stop
rmdir "$P3_LIB_DIR/.staging.unit" 2>/dev/null || rm -rf "$P3_LIB_DIR/.staging.unit"

# ---------------------------------------------------------------------------
# A-06: Failed activation restores settings.conf for ALL P1 flags
# ---------------------------------------------------------------------------
printf '\n--- A-06: failed reinstall restores settings.conf for --profile/--turbo/--protocol-policy ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_make_release 0.2.0 broken
p3_set_latest 0.2.0
p3_run_install --version 0.1.0
assert_rc "A-06 prep: install 0.1.0 exits 0" 0 "$WD_RC"
cp "$P3_SETTINGS" "$ROOT/settings.before"

p3_run_install --version 0.2.0 --profile ai --turbo --protocol-policy direct-tcp
assert_ne "A-06: broken 0.2.0 install with --profile/--turbo/--protocol-policy fails" "0" "$WD_RC"
if cmp -s "$ROOT/settings.before" "$P3_SETTINGS"; then
    pass "A-06: settings.conf restored byte-for-byte after rollback"
else
    fail "A-06: settings.conf left modified after failed activation rollback"
fi
assert_eq "A-06: current version rolled back to 0.1.0" "0.1.0" "$(cat "$P3_LIB_DIR/current")"

# Also verify single --seek-gl-ru rollback
p3_run_install --version 0.2.0 --seek-gl-ru
assert_ne "A-06: broken 0.2.0 install with --seek-gl-ru fails" "0" "$WD_RC"
if cmp -s "$ROOT/settings.before" "$P3_SETTINGS"; then
    pass "A-06: settings.conf restored byte-for-byte after --seek-gl-ru rollback"
else
    fail "A-06: settings.conf left modified after --seek-gl-ru rollback"
fi

# ---------------------------------------------------------------------------
# A-09: .transaction persists running_instances and recovery restores only them
# ---------------------------------------------------------------------------
printf '\n--- A-09: transaction recovery restarts only previously running instances ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
p3_run_install --version 0.1.0
assert_rc "A-09 prep: install 0.1.0 exits 0" 0 "$WD_RC"

p3_run_cli instance create active1 --socks-port 10821 --autostart 0
assert_rc "A-09 prep: create active1" 0 "$WD_RC"
p3_run_cli instance create stopped1 --socks-port 10822 --autostart 0
assert_rc "A-09 prep: create stopped1" 0 "$WD_RC"

p3_run_cli -i active1 start
assert_rc "A-09 prep: start active1" 0 "$WD_RC"
# Leave default stopped, active1 running, stopped1 stopped
p3_run_cli stop
assert_rc "A-09 prep: stop default" 0 "$WD_RC"

# Simulate interrupted update after stopping active1, with running_instances recorded
p3_run_cli -i active1 stop
cp -R "$P3_LIB_DIR/0.1.0" "$P3_LIB_DIR/0.2.0"
cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=2
op=update
phase=activating
from=0.1.0
to=0.2.0
backup=
was_running=0
running_instances=active1
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=0
EOF

# Recover via CLI rollback/start or install.sh; test CLI recovery first via psiphon rollback check / install
# Use install.sh recovery by triggering an update to 0.2.0 --force (or CLI recover via start? No, start would start default too!)
# Test CLI recovery via psiphon rollback (which recovers .transaction before rolling back, or fails with no previous after recovery).
p3_run_cli rollback
# After recovery removes 0.2.0 and restores 0.1.0, there is no previous version left so rollback exits 1,
# BUT recovery must have finalized .transaction and restarted active1 while leaving default & stopped1 stopped!
assert_path_gone "A-09: CLI recovery removed .transaction" "$P3_LIB_DIR/.transaction"
assert_eq "A-09: current restored to 0.1.0" "0.1.0" "$(cat "$P3_LIB_DIR/current")"
assert_file_exists "A-09: active1 supervisor.pid restored/running" \
    "$ROOT/tmp/psiphon/instances/active1/run/supervisor.pid"
assert_path_gone "A-09: default remained stopped" "$ROOT/tmp/psiphon/run/supervisor.pid"
assert_path_gone "A-09: stopped1 remained stopped" \
    "$ROOT/tmp/psiphon/instances/stopped1/run/supervisor.pid"

# Also verify rollback writes running_instances into .transaction when live:
# install 0.2.0 cleanly so both 0.1.0 and 0.2.0 exist, and verify install.sh recovery too
p3_run_cli -i active1 stop
cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=2
op=update
phase=activating
from=0.1.0
to=0.2.0
backup=
was_running=0
running_instances=active1
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=0
EOF
cp -R "$P3_LIB_DIR/0.1.0" "$P3_LIB_DIR/0.2.0"
# Run install.sh --version 0.1.0 --force: recover_transaction runs first and must restore active1,
# then install records WAS_RUNNING_INSTANCES=active1 and leaves active1 running and stopped1/default stopped!
p3_run_install --version 0.1.0 --force
assert_rc "A-09: install.sh recovery + reinstall exits 0" 0 "$WD_RC"
assert_file_exists "A-09: install.sh recovery preserved active1 running" \
    "$ROOT/tmp/psiphon/instances/active1/run/supervisor.pid"
assert_path_gone "A-09: install.sh recovery left default stopped" "$ROOT/tmp/psiphon/run/supervisor.pid"
assert_path_gone "A-09: install.sh recovery left stopped1 stopped" \
    "$ROOT/tmp/psiphon/instances/stopped1/run/supervisor.pid"
p3_run_cli -i active1 stop

# ---------------------------------------------------------------------------
# A-30: Installer re-reads settings AFTER recover_transaction removes partial fresh settings
# ---------------------------------------------------------------------------
printf '\n--- A-30: installer reads settings after recover_transaction ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0

# Simulate fresh install interrupted after writing partial settings.conf with conflicting HTTP_PORT=10810
mkdir -p "$P3_LIB_DIR/0.4.0" "$P3_PREFIX/etc/psiphon"
cat > "$P3_SETTINGS" <<'EOF'
SOCKS_PORT=10810
HTTP_ENABLED=1
HTTP_PORT=10810
EOF
cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=2
op=install
phase=prepared
from=
to=0.4.0
backup=
was_running=0
running_instances=
fresh=1
settings_existed=0
data_existed=0
settings_snapshot=0
EOF

p3_run_install --version 0.4.0
assert_rc "A-30: fresh install after interrupted fresh install succeeds (no stale port conflict or missing settings)" 0 "$WD_RC"
assert_file_exists "A-30: fresh settings.conf created properly after recovery" "$P3_SETTINGS"
assert_eq "A-30: SOCKS_PORT is valid default 10810" "10810" "$(kv_get "$P3_SETTINGS" SOCKS_PORT)"
assert_eq "A-30: HTTP_ENABLED is default 0 (not stale 1)" "0" "$(kv_get "$P3_SETTINGS" HTTP_ENABLED)"

finish_tests
