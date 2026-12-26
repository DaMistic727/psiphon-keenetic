#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 08 audit findings:
# - A-11: S99psiphon stop_orphans must NOT kill another instance's active psiphon-watchdog
# - A-27: psiphon-watchdogd must NOT delete an incomplete watchdog.lock dir (race window)
# - A-38: psiphon-supervisor must fail closed (reap child, no STATE=running) on generation/PID write error
# - A-75: two direct concurrent psiphon-supervisor launches serialize via atomic lock (single client)

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

# ---------------------------------------------------------------------------
# A-11: stop_orphans must not kill another instance's running psiphon-watchdog
# ---------------------------------------------------------------------------
printf '\n--- A-11: S99psiphon default stop must not kill named instance watchdog ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0 --no-watchdog
assert_rc "A-11 prep: install 0.4.0 exits 0" 0 "$WD_RC"
p3_run_cli instance create test --socks-port 10820 --region DE
assert_rc "A-11 prep: create instance test exits 0" 0 "$WD_RC"

# Launch a stub process with argv matching installed sbin/psiphon-watchdog and PSIPHON_INSTANCE=test
_a11_stub="$P3_PREFIX/sbin/psiphon-watchdog"
_a11_real_wd="$(readlink "$_a11_stub")"
rm -f "$_a11_stub"
cat > "$_a11_stub" <<'EOF'
#!/bin/sh
_got_term=0
trap '_got_term=1; printf "TERM\n" > "$A11_MARKER"; exit 143' TERM INT
printf 'started\n' > "$A11_STARTED"
while [ "$_got_term" = 0 ]; do
    sleep 1 &
    wait $! 2>/dev/null || true
done
EOF
chmod 755 "$_a11_stub"

A11_MARKER="$ROOT/a11_term.marker"
A11_STARTED="$ROOT/a11_started.marker"
export A11_MARKER A11_STARTED
PSIPHON_ROOT="$ROOT" PSIPHON_INSTANCE="test" "$_a11_stub" </dev/null >/dev/null 2>&1 &
_a11_pid=$!
wait_for_file "$A11_STARTED" 30 || true
assert_file_exists "A-11 prep: test instance watchdog process started" "$A11_STARTED"

# Stop default explicitly (PSIPHON_INSTANCE=default)
PSIPHON_ROOT="$ROOT" PSIPHON_INSTANCE="default" \
    PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$P3_INIT" stop </dev/null >"$ROOT/out" 2>"$ROOT/err"
assert_rc "A-11: S99psiphon PSIPHON_INSTANCE=default stop exits 0" 0 "$?"

if test_pid_alive "$_a11_pid"; then
    pass "A-11: named instance psiphon-watchdog survived default stop"
else
    fail "A-11: named instance psiphon-watchdog was killed by default stop"
fi
assert_file_absent "A-11: named instance psiphon-watchdog did not receive TERM" "$A11_MARKER"

kill -KILL "$_a11_pid" 2>/dev/null || true
wait "$_a11_pid" 2>/dev/null || true
ln -sf "$_a11_real_wd" "$_a11_stub"

# ---------------------------------------------------------------------------
# A-27: incomplete watchdog.lock dir must NOT be deleted as stale
# ---------------------------------------------------------------------------
printf '\n--- A-27: incomplete watchdog.lock directory fails closed instead of deleting ---\n'
_a27_root=$(mktemp -d "${TMPDIR:-/tmp}/a27.XXXXXX")
mkdir -p "$_a27_root/opt/etc/psiphon" "$_a27_root/opt/sbin" \
         "$_a27_root/tmp/psiphon/run/watchdog.lock" "$_a27_root/tmp/psiphon/state" \
         "$_a27_root/tmp/psiphon/log"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_a27_root/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/sbin/psiphon-watchdogd" "$_a27_root/opt/sbin/psiphon-watchdogd"
chmod 755 "$_a27_root/opt/sbin/psiphon-watchdogd"
cat > "$_a27_root/opt/sbin/psiphon-watchdog" <<'EOF'
#!/bin/sh
printf 'core_ran\n' >> "$A27_CORE_LOG"
exit 0
EOF
chmod 755 "$_a27_root/opt/sbin/psiphon-watchdog"
# Place a sentinel inside incomplete watchdog.lock (no pid, no start)
printf 'in-progress\n' > "$_a27_root/tmp/psiphon/run/watchdog.lock/.sentinel"

A27_CORE_LOG="$_a27_root/core.log"
export A27_CORE_LOG
PSIPHON_ROOT="$_a27_root" "$TEST_SHELL_BIN" "$_a27_root/opt/sbin/psiphon-watchdogd" \
    </dev/null >"$_a27_root/out" 2>"$_a27_root/err" &
_a27_pid=$!
# Wait up to 8s for watchdogd to fail closed (not hang as a daemon)
_a27_waited=0
while test_pid_alive "$_a27_pid" && [ "$_a27_waited" -lt 80 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _a27_waited=$((_a27_waited + 1))
done
if test_pid_alive "$_a27_pid"; then
    kill -TERM "$_a27_pid" 2>/dev/null || true
    wait "$_a27_pid" 2>/dev/null || true
    fail "A-27: watchdogd broke incomplete lock and started running as daemon"
else
    wait "$_a27_pid"
    _a27_rc=$?
    assert_ne "A-27: watchdogd exited non-zero on incomplete lock dir" "0" "$_a27_rc"
fi
assert_file_exists "A-27: incomplete watchdog.lock sentinel was NOT deleted" \
    "$_a27_root/tmp/psiphon/run/watchdog.lock/.sentinel"
assert_file_absent "A-27: watchdog core was NOT executed" "$A27_CORE_LOG"
rm -rf "$_a27_root"

# ---------------------------------------------------------------------------
# A-38: supervisor fails closed on generation or client.pid write failure
# ---------------------------------------------------------------------------
printf '\n--- A-38: supervisor fails closed on generation / client.pid persistence error ---\n'
_a38_root=$(mktemp -d "${TMPDIR:-/tmp}/a38.XXXXXX")
mkdir -p "$_a38_root/opt/etc/psiphon" "$_a38_root/opt/sbin" \
         "$_a38_root/tmp/psiphon/run" "$_a38_root/tmp/psiphon/log"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_a38_root/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/sbin/psiphon-supervisor" "$_a38_root/opt/sbin/psiphon-supervisor"
chmod 755 "$_a38_root/opt/sbin/psiphon-supervisor"
cat > "$_a38_root/opt/sbin/psiphon-run" <<'EOF'
#!/bin/sh
trap 'exit 0' TERM INT
printf '%s\n' "$$" > "$A38_CHILD_MARKER"
while :; do
    sleep 10 &
    wait $! 2>/dev/null || true
done
EOF
chmod 755 "$_a38_root/opt/sbin/psiphon-run"

# Make $GEN_FILE a directory so mv -f "$GEN_FILE.tmp.$$" "$GEN_FILE" fails deterministically!
mkdir -p "$_a38_root/tmp/psiphon/run/generation"
A38_CHILD_MARKER="$_a38_root/child.pid"
export A38_CHILD_MARKER

PSIPHON_ROOT="$_a38_root" "$TEST_SHELL_BIN" "$_a38_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_a38_root/out" 2>"$_a38_root/err" &
_a38_pid=$!
_a38_w=0
while test_pid_alive "$_a38_pid" && [ "$_a38_w" -lt 40 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _a38_w=$((_a38_w + 1))
done
if test_pid_alive "$_a38_pid"; then
    kill -TERM "$_a38_pid" 2>/dev/null || true
    wait "$_a38_pid" 2>/dev/null || true
    fail "A-38 (gen fail): supervisor stayed running despite generation persist error"
else
    wait "$_a38_pid"
    _a38_rc=$?
    assert_ne "A-38 (gen fail): supervisor exited non-zero" "0" "$_a38_rc"
fi
assert_file_absent "A-38 (gen fail): client was NOT launched when generation persist failed" "$A38_CHILD_MARKER"
if [ -f "$A38_CHILD_MARKER" ]; then
    kill -KILL "$(cat "$A38_CHILD_MARKER")" 2>/dev/null || true
fi

# Now restore generation file and block client.pid by making client.pid a directory!
rmdir "$_a38_root/tmp/psiphon/run/generation" 2>/dev/null || rm -rf "$_a38_root/tmp/psiphon/run/generation"
rm -f "$A38_CHILD_MARKER"
mkdir -p "$_a38_root/tmp/psiphon/run/client.pid"

PSIPHON_ROOT="$_a38_root" "$TEST_SHELL_BIN" "$_a38_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_a38_root/out2" 2>"$_a38_root/err2" &
_a38_pid2=$!
_a38_w=0
while test_pid_alive "$_a38_pid2" && [ "$_a38_w" -lt 60 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _a38_w=$((_a38_w + 1))
done
if test_pid_alive "$_a38_pid2"; then
    kill -TERM "$_a38_pid2" 2>/dev/null || true
    wait "$_a38_pid2" 2>/dev/null || true
    fail "A-38 (client.pid fail): supervisor stayed running despite client.pid persist error"
else
    wait "$_a38_pid2"
    _a38_rc2=$?
    assert_ne "A-38 (client.pid fail): supervisor exited non-zero" "0" "$_a38_rc2"
fi
if [ -f "$A38_CHILD_MARKER" ]; then
    _a38_cpid=$(cat "$A38_CHILD_MARKER")
    if test_pid_alive "$_a38_cpid"; then
        kill -KILL "$_a38_cpid" 2>/dev/null || true
        fail "A-38 (client.pid fail): leaked child PID $_a38_cpid still alive"
    else
        pass "A-38 (client.pid fail): child process was reaped cleanly"
    fi
else
    pass "A-38 (client.pid fail): child stopped before writing marker"
fi
rm -rf "$_a38_root"

# ---------------------------------------------------------------------------
# A-75: direct concurrent supervisor launches serialize atomically
# ---------------------------------------------------------------------------
printf '\n--- A-75: concurrent direct psiphon-supervisor launches start only one client ---\n'
_a75_root=$(mktemp -d "${TMPDIR:-/tmp}/a75.XXXXXX")
mkdir -p "$_a75_root/opt/etc/psiphon" "$_a75_root/opt/sbin" \
         "$_a75_root/tmp/psiphon/run" "$_a75_root/tmp/psiphon/log"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_a75_root/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/sbin/psiphon-supervisor" "$_a75_root/opt/sbin/psiphon-supervisor"
chmod 755 "$_a75_root/opt/sbin/psiphon-supervisor"
cat > "$_a75_root/opt/sbin/psiphon-run" <<'EOF'
#!/bin/sh
printf '%s\n' "$$" >> "$A75_LAUNCH_LOG"
trap 'exit 0' TERM INT
while :; do
    sleep 10 &
    wait $! 2>/dev/null || true
done
EOF
chmod 755 "$_a75_root/opt/sbin/psiphon-run"

A75_LAUNCH_LOG="$_a75_root/launches.log"
export A75_LAUNCH_LOG
_a75_go="$_a75_root/go"

# Launch 4 direct supervisors from a synchronized barrier
_a75_pids=""
for _i in 1 2 3 4; do
    (
        while [ ! -f "$_a75_go" ]; do :; done
        exec env PSIPHON_ROOT="$_a75_root" "$TEST_SHELL_BIN" "$_a75_root/opt/sbin/psiphon-supervisor" \
            </dev/null >"$_a75_root/sup.$_i.out" 2>"$_a75_root/sup.$_i.err"
    ) &
    _a75_pids="$_a75_pids $!"
done
: > "$_a75_go"
sleep 2

_a75_alive=0
for _p in $_a75_pids; do
    if test_pid_alive "$_p"; then
        _a75_alive=$((_a75_alive + 1))
    fi
done
assert_eq "A-75: exactly 1 supervisor survived concurrent barrier launch" "1" "$_a75_alive"
_a75_launches=$(wc -l < "$A75_LAUNCH_LOG" 2>/dev/null | tr -d ' \t\r\n')
assert_eq "A-75: exactly 1 client process was launched" "1" "${_a75_launches:-0}"
if [ -L "$_a75_root/tmp/psiphon/run/supervisor.lock" ]; then
    pass "A-75: supervisor.lock symlink exists while running"
else
    fail "A-75: supervisor.lock symlink missing while running"
fi

# Clean stop of winner + stale lock recovery after SIGKILL
for _p in $_a75_pids; do
    if test_pid_alive "$_p"; then
        kill -KILL "$_p" 2>/dev/null || true
    fi
    wait "$_p" 2>/dev/null || true
done
# Also kill any fake child left by SIGKILLed supervisor
if [ -r "$A75_LAUNCH_LOG" ]; then
    while IFS= read -r _cp; do
        kill -KILL "$_cp" 2>/dev/null || true
    done < "$A75_LAUNCH_LOG"
fi

# New supervisor recovers stale supervisor.lock after SIGKILL
PSIPHON_ROOT="$_a75_root" "$TEST_SHELL_BIN" "$_a75_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_a75_root/sup.rec.out" 2>"$_a75_root/sup.rec.err" &
_a75_rec=$!
sleep 1
if test_pid_alive "$_a75_rec"; then
    pass "A-75: new supervisor recovered stale lock after SIGKILL"
else
    fail "A-75: new supervisor failed to recover stale lock after SIGKILL"
fi
kill -TERM "$_a75_rec" 2>/dev/null || true
wait "$_a75_rec" 2>/dev/null || true
assert_file_absent "A-75: supervisor.lock cleaned on normal TERM exit" \
    "$_a75_root/tmp/psiphon/run/supervisor.lock"
rm -rf "$_a75_root"

finish_tests
