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

# ---------------------------------------------------------------------------
# A-27 / Point 1: watchdogd atomic LOCK_DIR publish, bakery gate & stale .tmp recovery
# ---------------------------------------------------------------------------
printf '\n--- A-27 (targeted): watchdogd bakery gate, atomic LOCK_DIR, stale .tmp cleanup ---\n'
_a27b_root=$(mktemp -d "${TMPDIR:-/tmp}/a27b.XXXXXX")
mkdir -p "$_a27b_root/opt/etc/psiphon" "$_a27b_root/opt/sbin" \
         "$_a27b_root/tmp/psiphon/run" "$_a27b_root/tmp/psiphon/state" \
         "$_a27b_root/tmp/psiphon/log"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_a27b_root/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/sbin/psiphon-watchdogd" "$_a27b_root/opt/sbin/psiphon-watchdogd"
chmod 755 "$_a27b_root/opt/sbin/psiphon-watchdogd"
cat > "$_a27b_root/opt/sbin/psiphon-watchdog" <<'EOF'
#!/bin/sh
printf '%s\n' "$$" >> "$A27B_CORE_LOG"
sleep 1
exit 0
EOF
chmod 755 "$_a27b_root/opt/sbin/psiphon-watchdog"
A27B_CORE_LOG="$_a27b_root/core.log"
export A27B_CORE_LOG

# Seed stale arbiter, stale staging dir from crashed SIGKILL, and a stale bakery claim
ln -s "999999:linux:1" "$_a27b_root/tmp/psiphon/run/watchdog.lock.arbiter"
mkdir -p "$_a27b_root/tmp/psiphon/run/watchdog.lock.tmp.999999"
mkdir -p "$_a27b_root/tmp/psiphon/run/watchdog.lock.gate"
ln -s "1" "$_a27b_root/tmp/psiphon/run/watchdog.lock.gate/t.999999-linux1"

# Launch 3 concurrent watchdogd --once processes at a synchronized barrier
_a27b_go="$_a27b_root/go"
_a27b_pids=""
for _i in 1 2 3; do
    (
        while [ ! -f "$_a27b_go" ]; do :; done
        exec env PSIPHON_ROOT="$_a27b_root" "$TEST_SHELL_BIN" "$_a27b_root/opt/sbin/psiphon-watchdogd" --once \
            </dev/null >"$_a27b_root/wd.$_i.out" 2>"$_a27b_root/wd.$_i.err"
    ) &
    _a27b_pids="$_a27b_pids $!"
done
: > "$_a27b_go"
_a27b_ok=0
_a27b_busy=0
_a27b_other=0
for _p in $_a27b_pids; do
    _rc=0
    wait "$_p" || _rc=$?
    case "$_rc" in
        0) _a27b_ok=$((_a27b_ok + 1)) ;;
        75) _a27b_busy=$((_a27b_busy + 1)) ;;
        *) _a27b_other=$((_a27b_other + 1)) ;;
    esac
done
assert_eq "A-27 (targeted): exactly 1 watchdogd --once won lock over stale arbiter/gate" "1" "$_a27b_ok"
assert_eq "A-27 (targeted): 2 concurrent watchdogd --once exited 75 (busy)" "2" "$_a27b_busy"
assert_eq "A-27 (targeted): 0 unexpected watchdogd errors" "0" "$_a27b_other"
assert_path_gone "A-27 (targeted): stale staging dir watchdog.lock.tmp.999999 cleaned" \
    "$_a27b_root/tmp/psiphon/run/watchdog.lock.tmp.999999"
assert_path_gone "A-27 (targeted): stale bakery claim cleaned" \
    "$_a27b_root/tmp/psiphon/run/watchdog.lock.gate/t.999999-linux1"
assert_path_gone "A-27 (targeted): watchdog.lock released after --once" \
    "$_a27b_root/tmp/psiphon/run/watchdog.lock"
assert_path_gone "A-27 (targeted): watchdog.lock.arbiter released after --once" \
    "$_a27b_root/tmp/psiphon/run/watchdog.lock.arbiter"
rm -rf "$_a27b_root"

# ---------------------------------------------------------------------------
# A-75 / Point 7: supervisor crash orphan cleanup & cross-instance isolation
# ---------------------------------------------------------------------------
printf '\n--- A-75 (targeted): direct recovery reaps own orphan client and isolates other instances ---\n'
_a75b_root=$(mktemp -d "${TMPDIR:-/tmp}/a75b.XXXXXX")
mkdir -p "$_a75b_root/opt/etc/psiphon" "$_a75b_root/opt/etc/psiphon/instances/ai" \
         "$_a75b_root/opt/sbin" "$_a75b_root/opt/etc/init.d" \
         "$_a75b_root/tmp/psiphon/run" "$_a75b_root/tmp/psiphon/log" \
         "$_a75b_root/tmp/psiphon/instances/ai/run" "$_a75b_root/tmp/psiphon/instances/ai/log"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_a75b_root/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_a75b_root/opt/etc/psiphon/instances/ai/settings.conf"
cp "$REPO_DIR/etc/psiphon/psiphon.config.in" "$_a75b_root/opt/etc/psiphon/psiphon.config.in"
cp "$REPO_DIR/sbin/psiphon-supervisor" "$_a75b_root/opt/sbin/psiphon-supervisor"
cp "$REPO_DIR/etc/init.d/S99psiphon" "$_a75b_root/opt/etc/init.d/S99psiphon"
chmod 755 "$_a75b_root/opt/sbin/psiphon-supervisor" "$_a75b_root/opt/etc/init.d/S99psiphon"
cat > "$_a75b_root/opt/sbin/psiphon-run" <<'EOF'
#!/bin/sh
printf '%s %s\n' "${PSIPHON_INSTANCE:-default}" "$$" >> "$A75B_LOG"
trap 'exit 0' TERM INT
while :; do
    sleep 10 &
    wait $! 2>/dev/null || true
done
EOF
chmod 755 "$_a75b_root/opt/sbin/psiphon-run"
A75B_LOG="$_a75b_root/launches.log"
export A75B_LOG

# Start both default and ai supervisors directly
PSIPHON_ROOT="$_a75b_root" PSIPHON_INSTANCE=default \
    "$TEST_SHELL_BIN" "$_a75b_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_a75b_root/def.out" 2>"$_a75b_root/def.err" &
_def_sup=$!
PSIPHON_ROOT="$_a75b_root" PSIPHON_INSTANCE=ai \
    "$TEST_SHELL_BIN" "$_a75b_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_a75b_root/ai.out" 2>"$_a75b_root/ai.err" &
_ai_sup=$!

wait_for_file "$_a75b_root/tmp/psiphon/run/client.pid" 50 || true
wait_for_file "$_a75b_root/tmp/psiphon/instances/ai/run/client.pid" 50 || true
_def_cli_old=$(cat "$_a75b_root/tmp/psiphon/run/client.pid" 2>/dev/null || true)
_ai_cli=$(cat "$_a75b_root/tmp/psiphon/instances/ai/run/client.pid" 2>/dev/null || true)
_a75b_w=0
while [ "$_a75b_w" -lt 50 ]; do
    if [ -n "$_def_cli_old" ] && [ -n "$_ai_cli" ] && \
       grep -q "^default $_def_cli_old\$" "$A75B_LOG" 2>/dev/null && \
       grep -q "^ai $_ai_cli\$" "$A75B_LOG" 2>/dev/null; then
        break
    fi
    sleep 0.1 2>/dev/null || sleep 1
    _a75b_w=$((_a75b_w + 1))
done
assert_ne "A-75 (targeted) prep: default client running" "" "$_def_cli_old"
assert_ne "A-75 (targeted) prep: ai client running" "" "$_ai_cli"

# Verify supervisor.lock token encodes instance name
_def_lk="$(readlink "$_a75b_root/tmp/psiphon/run/supervisor.lock" 2>/dev/null || true)"
assert_contains "A-75 (targeted): default supervisor.lock encodes instance" "$_def_lk" "|default"

# Crash default supervisor with SIGKILL (leaving default orphan client alive!)
kill -KILL "$_def_sup" 2>/dev/null || true
wait "$_def_sup" 2>/dev/null || true
if test_pid_alive "$_def_cli_old"; then
    pass "A-75 (targeted): default orphan client survived supervisor SIGKILL"
else
    fail "A-75 (targeted): default orphan client unexpectedly died"
fi

# Direct restart of default supervisor MUST reap default's orphan client before launching new one,
# AND leave ai supervisor + ai client completely untouched!
PSIPHON_ROOT="$_a75b_root" PSIPHON_INSTANCE=default \
    "$TEST_SHELL_BIN" "$_a75b_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_a75b_root/def2.out" 2>"$_a75b_root/def2.err" &
_def_sup2=$!
sleep 2
if wait_pid_gone "$_def_cli_old" 30; then
    pass "A-75 (targeted): direct supervisor recovery reaped own orphan client ($_def_cli_old)"
else
    fail "A-75 (targeted): orphan client $_def_cli_old leaked alongside new supervisor"
fi
_def_cli_new=$(cat "$_a75b_root/tmp/psiphon/run/client.pid" 2>/dev/null || true)
assert_ne "A-75 (targeted): new default client launched with new PID" "$_def_cli_old" "$_def_cli_new"
if test_pid_alive "$_def_cli_new"; then
    pass "A-75 (targeted): new default client is alive ($_def_cli_new)"
else
    fail "A-75 (targeted): new default client not alive"
fi
if test_pid_alive "$_ai_sup" && test_pid_alive "$_ai_cli"; then
    pass "A-75 (targeted): ai supervisor and client survived default crash+recovery"
else
    fail "A-75 (targeted): ai affected by default crash+recovery (sup=$_ai_sup cli=$_ai_cli)"
fi

# Now crash ai supervisor with SIGKILL (leaving ai orphan client alive) and stop default via S99psiphon!
kill -KILL "$_ai_sup" 2>/dev/null || true
wait "$_ai_sup" 2>/dev/null || true
PSIPHON_ROOT="$_a75b_root" PSIPHON_INSTANCE=default \
    "$TEST_SHELL_BIN" "$_a75b_root/opt/etc/init.d/S99psiphon" stop \
    </dev/null >"$_a75b_root/s99stop.out" 2>"$_a75b_root/s99stop.err"
assert_rc "A-75 (targeted): S99psiphon default stop exits 0" 0 "$?"
if test_pid_alive "$_ai_cli"; then
    pass "A-75 (targeted): ai orphan client survived S99psiphon default stop after ai supervisor crash"
else
    fail "A-75 (targeted): ai orphan client was killed by default stop!"
fi

# Clean up remaining test processes
kill -TERM "$_def_sup2" "$_def_cli_old" "$_def_cli_new" "$_ai_cli" 2>/dev/null || true
sleep 1
kill -KILL "$_def_sup2" "$_def_cli_old" "$_def_cli_new" "$_ai_cli" 2>/dev/null || true
wait "$_def_sup2" 2>/dev/null || true
rm -rf "$_a75b_root"

# ---------------------------------------------------------------------------
# PR16-1: supervisor orphan recovery preserves PID/token on failed TERM/KILL
#         across consecutive starts, prevents duplicate clients, isolates
#         instances, respects PID reuse, and closes launch_client() PID window
# ---------------------------------------------------------------------------
printf '\n--- PR16-1: supervisor orphan recovery fails closed across consecutive starts ---\n'
_pr1_root=$(mktemp -d "${TMPDIR:-/tmp}/pr16sup.XXXXXX")
mkdir -p "$_pr1_root/opt/etc/psiphon" "$_pr1_root/opt/etc/psiphon/instances/ai" \
         "$_pr1_root/opt/sbin" \
         "$_pr1_root/tmp/psiphon/run" "$_pr1_root/tmp/psiphon/log" \
         "$_pr1_root/tmp/psiphon/instances/ai/run" "$_pr1_root/tmp/psiphon/instances/ai/log"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_pr1_root/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_pr1_root/opt/etc/psiphon/instances/ai/settings.conf"
cp "$REPO_DIR/sbin/psiphon-supervisor" "$_pr1_root/opt/sbin/psiphon-supervisor"
chmod 755 "$_pr1_root/opt/sbin/psiphon-supervisor"

cat > "$_pr1_root/opt/sbin/psiphon-run" <<'EOF'
#!/bin/sh
_inst="${PSIPHON_INSTANCE:-default}"
if [ "$_inst" = "default" ]; then
    _rdir="$PSIPHON_ROOT/tmp/psiphon/run"
else
    _rdir="$PSIPHON_ROOT/tmp/psiphon/instances/$_inst/run"
fi
_seen_pid="$(cat "$_rdir/client.pid" 2>/dev/null || true)"
_seen_tok="$(cat "$_rdir/client.pid.start" 2>/dev/null || true)"
printf '%s %s seen_pid=%s seen_tok=%s\n' "$_inst" "$$" "$_seen_pid" "${_seen_tok:+yes}" >> "$PR1_LOG"
trap 'exit 0' TERM INT
while :; do
    sleep 10 &
    wait $! 2>/dev/null || true
done
EOF
chmod 755 "$_pr1_root/opt/sbin/psiphon-run"
PR1_LOG="$_pr1_root/launches.log"
export PR1_LOG

# Start both default and ai supervisors
PSIPHON_ROOT="$_pr1_root" PSIPHON_INSTANCE=default \
    "$TEST_SHELL_BIN" "$_pr1_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_pr1_root/def.out" 2>"$_pr1_root/def.err" &
_pr1_def_sup=$!
PSIPHON_ROOT="$_pr1_root" PSIPHON_INSTANCE=ai \
    "$TEST_SHELL_BIN" "$_pr1_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_pr1_root/ai.out" 2>"$_pr1_root/ai.err" &
_pr1_ai_sup=$!

wait_for_file "$_pr1_root/tmp/psiphon/run/client.pid" 50 || true
wait_for_file "$_pr1_root/tmp/psiphon/instances/ai/run/client.pid" 50 || true
_pr1_def_cli=$(cat "$_pr1_root/tmp/psiphon/run/client.pid" 2>/dev/null || true)
_pr1_def_tok=$(cat "$_pr1_root/tmp/psiphon/run/client.pid.start" 2>/dev/null || true)
_pr1_ai_cli=$(cat "$_pr1_root/tmp/psiphon/instances/ai/run/client.pid" 2>/dev/null || true)
_pr1_w=0
while [ "$_pr1_w" -lt 50 ]; do
    if [ -n "$_pr1_def_cli" ] && [ -n "$_pr1_ai_cli" ] && \
       grep -q "^default $_pr1_def_cli " "$PR1_LOG" 2>/dev/null && \
       grep -q "^ai $_pr1_ai_cli " "$PR1_LOG" 2>/dev/null; then
        break
    fi
    sleep 0.1 2>/dev/null || sleep 1
    _pr1_w=$((_pr1_w + 1))
done
assert_ne "PR16-1 prep: default client PID recorded" "" "$_pr1_def_cli"
assert_ne "PR16-1 prep: default client start token recorded" "" "$_pr1_def_tok"
assert_ne "PR16-1 prep: ai client PID recorded" "" "$_pr1_ai_cli"

# Crash default supervisor with SIGKILL so default client becomes a live orphan
kill -KILL "$_pr1_def_sup" 2>/dev/null || true
wait "$_pr1_def_sup" 2>/dev/null || true
if test_pid_alive "$_pr1_def_cli"; then
    pass "PR16-1 prep: default orphan client survived supervisor SIGKILL"
else
    fail "PR16-1 prep: default orphan client unexpectedly died"
fi

# Harness simulating failed TERM and KILL against $_pr1_def_cli (e.g., D-state process)
_pr1_harness="$_pr1_root/unkillable_sup.sh"
cat > "$_pr1_harness" <<EOF
#!/bin/sh
kill() {
    for _ka in "\$@"; do
        if [ "\$_ka" = "$_pr1_def_cli" ]; then
            case "\$*" in
                *-0*) command kill "\$@"; return \$? ;;
                *) return 1 ;;
            esac
        fi
    done
    command kill "\$@"
}
. "$_pr1_root/opt/sbin/psiphon-supervisor"
EOF
chmod 755 "$_pr1_harness"

# Consecutive start #1 with unkillable orphan MUST fail closed AND preserve client.pid + .start
PSIPHON_ROOT="$_pr1_root" PSIPHON_INSTANCE=default \
    "$TEST_SHELL_BIN" "$_pr1_harness" \
    </dev/null >"$_pr1_root/try1.out" 2>"$_pr1_root/try1.err" &
_pr1_s1=$!
_pr1_w=0
while test_pid_alive "$_pr1_s1" && [ "$_pr1_w" -lt 220 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _pr1_w=$((_pr1_w + 1))
done
if test_pid_alive "$_pr1_s1"; then
    kill -KILL "$_pr1_s1" 2>/dev/null || true
    wait "$_pr1_s1" 2>/dev/null || true
    fail "PR16-1 start #1: supervisor stayed running instead of aborting on surviving orphan"
else
    _pr1_rc1=0
    wait "$_pr1_s1" || _pr1_rc1=$?
    assert_ne "PR16-1 start #1: exits non-zero when orphan survives TERM/KILL" "0" "$_pr1_rc1"
fi
assert_file_exists "PR16-1 start #1: client.pid preserved while orphan alive" \
    "$_pr1_root/tmp/psiphon/run/client.pid"
assert_file_exists "PR16-1 start #1: client.pid.start preserved while orphan alive" \
    "$_pr1_root/tmp/psiphon/run/client.pid.start"
assert_eq "PR16-1 start #1: client.pid still holds orphan PID" "$_pr1_def_cli" \
    "$(cat "$_pr1_root/tmp/psiphon/run/client.pid" 2>/dev/null || true)"
assert_eq "PR16-1 start #1: client.pid.start still holds original token" "$_pr1_def_tok" \
    "$(cat "$_pr1_root/tmp/psiphon/run/client.pid.start" 2>/dev/null || true)"
assert_eq "PR16-1 start #1: no duplicate default client launched" "1" \
    "$(grep -c '^default ' "$PR1_LOG" 2>/dev/null || true)"
if test_pid_alive "$_pr1_ai_sup" && test_pid_alive "$_pr1_ai_cli"; then
    pass "PR16-1 start #1: ai instance remained untouched"
else
    fail "PR16-1 start #1: ai instance affected (sup=$_pr1_ai_sup cli=$_pr1_ai_cli)"
fi

# Consecutive start #2 with the SAME unkillable orphan MUST STILL fail closed and NOT spawn a duplicate!
PSIPHON_ROOT="$_pr1_root" PSIPHON_INSTANCE=default \
    "$TEST_SHELL_BIN" "$_pr1_harness" \
    </dev/null >"$_pr1_root/try2.out" 2>"$_pr1_root/try2.err" &
_pr1_s2=$!
_pr1_w=0
while test_pid_alive "$_pr1_s2" && [ "$_pr1_w" -lt 220 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _pr1_w=$((_pr1_w + 1))
done
if test_pid_alive "$_pr1_s2"; then
    kill -KILL "$_pr1_s2" 2>/dev/null || true
    wait "$_pr1_s2" 2>/dev/null || true
    # Clean any leaked duplicate client spawned during RED verification
    _pr1_dup=$(cat "$_pr1_root/tmp/psiphon/run/client.pid" 2>/dev/null || true)
    if [ -n "$_pr1_dup" ] && [ "$_pr1_dup" != "$_pr1_def_cli" ]; then
        kill -KILL "$_pr1_dup" 2>/dev/null || true
    fi
    fail "PR16-1 start #2: consecutive supervisor started running (duplicate client!)"
else
    _pr1_rc2=0
    wait "$_pr1_s2" || _pr1_rc2=$?
    assert_ne "PR16-1 start #2: consecutive start also exits non-zero" "0" "$_pr1_rc2"
fi
assert_file_exists "PR16-1 start #2: client.pid still preserved" \
    "$_pr1_root/tmp/psiphon/run/client.pid"
assert_file_exists "PR16-1 start #2: client.pid.start still preserved" \
    "$_pr1_root/tmp/psiphon/run/client.pid.start"
assert_eq "PR16-1 start #2: client.pid still holds orphan PID" "$_pr1_def_cli" \
    "$(cat "$_pr1_root/tmp/psiphon/run/client.pid" 2>/dev/null || true)"
assert_eq "PR16-1 start #2: client.pid.start still holds original token" "$_pr1_def_tok" \
    "$(cat "$_pr1_root/tmp/psiphon/run/client.pid.start" 2>/dev/null || true)"
assert_eq "PR16-1 start #2: still no duplicate default client launched" "1" \
    "$(grep -c '^default ' "$PR1_LOG" 2>/dev/null || true)"
if test_pid_alive "$_pr1_ai_sup" && test_pid_alive "$_pr1_ai_cli"; then
    pass "PR16-1 start #2: ai instance still untouched"
else
    fail "PR16-1 start #2: ai instance affected"
fi

# Consecutive start #3 (real kill succeeds): reaps original orphan and launches fresh client
PSIPHON_ROOT="$_pr1_root" PSIPHON_INSTANCE=default \
    "$TEST_SHELL_BIN" "$_pr1_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_pr1_root/try3.out" 2>"$_pr1_root/try3.err" &
_pr1_def_sup3=$!
if wait_pid_gone "$_pr1_def_cli" 50; then
    pass "PR16-1 start #3: normal restart reaped surviving orphan ($_pr1_def_cli)"
else
    fail "PR16-1 start #3: orphan $_pr1_def_cli still alive after normal restart"
fi
_pr1_w=0
_pr1_def_cli3=""
while [ "$_pr1_w" -lt 50 ]; do
    _pr1_def_cli3=$(cat "$_pr1_root/tmp/psiphon/run/client.pid" 2>/dev/null || true)
    if [ -n "$_pr1_def_cli3" ] && [ "$_pr1_def_cli3" != "$_pr1_def_cli" ] && \
       test_pid_alive "$_pr1_def_cli3" && \
       grep -q "^default $_pr1_def_cli3 " "$PR1_LOG" 2>/dev/null; then
        break
    fi
    sleep 0.1 2>/dev/null || sleep 1
    _pr1_w=$((_pr1_w + 1))
done
assert_ne "PR16-1 start #3: fresh default client started" "$_pr1_def_cli" "$_pr1_def_cli3"
assert_eq "PR16-1 start #3: exactly 2 default launches total" "2" \
    "$(grep -c '^default ' "$PR1_LOG" 2>/dev/null || true)"
if test_pid_alive "$_pr1_ai_sup" && test_pid_alive "$_pr1_ai_cli"; then
    pass "PR16-1 start #3: ai instance remained untouched across full recovery"
else
    fail "PR16-1 start #3: ai instance affected"
fi

# Check launch_client() fork-to-PID-publish window: psiphon-run MUST observe
# client.pid == $$ and non-empty client.pid.start ALREADY published at entry!
_pr1_last_line="$(grep '^default ' "$PR1_LOG" | tail -n 1)"
assert_contains "PR16-1 launch window: client.pid already matched child PID at psiphon-run entry" \
    "$_pr1_last_line" "seen_pid=$_pr1_def_cli3"
assert_contains "PR16-1 launch window: client.pid.start already present at psiphon-run entry" \
    "$_pr1_last_line" "seen_tok=yes"

# Stop default supervisor cleanly before PID reuse test
kill -TERM "$_pr1_def_sup3" 2>/dev/null || true
wait "$_pr1_def_sup3" 2>/dev/null || true

# On Linux (/proc), even if client.pid was missing/deleted, supervisor detects
# and reaps THIS instance's untracked orphan client without touching 'ai'.
if [ -d /proc ]; then
    PSIPHON_ROOT="$_pr1_root" PSIPHON_INSTANCE=default \
        "$TEST_SHELL_BIN" "$_pr1_root/opt/sbin/psiphon-supervisor" \
        </dev/null >"$_pr1_root/untr1.out" 2>"$_pr1_root/untr1.err" &
    _pr1_usup=$!
    wait_for_file "$_pr1_root/tmp/psiphon/run/client.pid" 50 || true
    _pr1_ucli=$(cat "$_pr1_root/tmp/psiphon/run/client.pid" 2>/dev/null || true)
    _pr1_w=0
    while [ "$_pr1_w" -lt 50 ]; do
        if [ -n "$_pr1_ucli" ] && grep -q "^default $_pr1_ucli " "$PR1_LOG" 2>/dev/null; then
            break
        fi
        sleep 0.1 2>/dev/null || sleep 1
        _pr1_w=$((_pr1_w + 1))
    done
    kill -KILL "$_pr1_usup" 2>/dev/null || true
    wait "$_pr1_usup" 2>/dev/null || true
    rm -f "$_pr1_root/tmp/psiphon/run/client.pid" "$_pr1_root/tmp/psiphon/run/client.pid.start"
    PSIPHON_ROOT="$_pr1_root" PSIPHON_INSTANCE=default \
        "$TEST_SHELL_BIN" "$_pr1_root/opt/sbin/psiphon-supervisor" \
        </dev/null >"$_pr1_root/untr2.out" 2>"$_pr1_root/untr2.err" &
    _pr1_usup2=$!
    if wait_pid_gone "$_pr1_ucli" 50; then
        pass "PR16-1 procfs: untracked own orphan client ($_pr1_ucli) reaped when client.pid missing"
    else
        fail "PR16-1 procfs: untracked own orphan client ($_pr1_ucli) leaked"
        kill -KILL "$_pr1_ucli" 2>/dev/null || true
    fi
    if test_pid_alive "$_pr1_ai_sup" && test_pid_alive "$_pr1_ai_cli"; then
        pass "PR16-1 procfs: ai instance untouched by default untracked orphan sweep"
    else
        fail "PR16-1 procfs: ai instance affected by default untracked orphan sweep"
    fi
    kill -TERM "$_pr1_usup2" 2>/dev/null || true
    wait "$_pr1_usup2" 2>/dev/null || true
fi

# PID reuse protection: stale client.pid pointing to a live foreign process MUST NOT kill it
sleep 30 &
_pr1_foreign=$!
printf '%s\n' "$_pr1_foreign" > "$_pr1_root/tmp/psiphon/run/client.pid"
printf 'linux:1\n' > "$_pr1_root/tmp/psiphon/run/client.pid.start"
PSIPHON_ROOT="$_pr1_root" PSIPHON_INSTANCE=default \
    "$TEST_SHELL_BIN" "$_pr1_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_pr1_root/reuse.out" 2>"$_pr1_root/reuse.err" &
_pr1_def_sup4=$!
_pr1_w=0
_pr1_def_cli4=""
while [ "$_pr1_w" -lt 50 ]; do
    _pr1_def_cli4=$(cat "$_pr1_root/tmp/psiphon/run/client.pid" 2>/dev/null || true)
    if [ -n "$_pr1_def_cli4" ] && [ "$_pr1_def_cli4" != "$_pr1_foreign" ] && test_pid_alive "$_pr1_def_cli4"; then
        break
    fi
    sleep 0.1 2>/dev/null || sleep 1
    _pr1_w=$((_pr1_w + 1))
done
if test_pid_alive "$_pr1_foreign"; then
    pass "PR16-1 PID reuse: live foreign process ($_pr1_foreign) was NOT killed"
else
    fail "PR16-1 PID reuse: foreign process ($_pr1_foreign) was killed!"
fi
assert_ne "PR16-1 PID reuse: supervisor replaced stale PID record with own client" "$_pr1_foreign" "$_pr1_def_cli4"

# Clean up PR16-1 processes
kill -TERM "$_pr1_def_sup4" "$_pr1_ai_sup" "$_pr1_foreign" "$_pr1_def_cli" "$_pr1_def_cli3" "$_pr1_def_cli4" "$_pr1_ai_cli" 2>/dev/null || true
sleep 1
kill -KILL "$_pr1_def_sup4" "$_pr1_ai_sup" "$_pr1_foreign" "$_pr1_def_cli" "$_pr1_def_cli3" "$_pr1_def_cli4" "$_pr1_ai_cli" 2>/dev/null || true
wait "$_pr1_def_sup4" "$_pr1_ai_sup" "$_pr1_foreign" 2>/dev/null || true
rm -rf "$_pr1_root"

finish_tests
