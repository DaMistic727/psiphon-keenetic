#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 12 audit findings:
# - A-26: psiphon-watchdogd --once acquires scheduler lock (exits 75 if busy) and never overwrites watchdogd.state on rc 75
# - A-28: psiphon-watchdogd honors WATCHDOG_ENABLED=0 and WATCHDOG_MODE=cron at startup and inside run_iteration
# - A-29: bin/psiphon extends freshness window to last_delay_sec+retry when live daemon is in same ok_gen with OK state
# - A-40: psiphon-watchdog finish_state exits 5 on write_state failure instead of masking error with || true

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

# ---------------------------------------------------------------------------
# Helper: isolated sandbox for watchdogd / watchdog / CLI tests
# ---------------------------------------------------------------------------
make_s12_env() {
    S12_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/s12.XXXXXX")
    S12_PREFIX="$S12_ROOT/opt"
    S12_RUN="$S12_ROOT/tmp/psiphon/run"
    S12_STATE="$S12_ROOT/tmp/psiphon/state"
    S12_LOG="$S12_ROOT/tmp/psiphon/log"
    mkdir -p "$S12_PREFIX/etc/psiphon" "$S12_PREFIX/sbin" "$S12_PREFIX/bin" \
             "$S12_PREFIX/lib/psiphon/0.4.0/lib" \
             "$S12_RUN" "$S12_STATE" "$S12_LOG"
    cp "$REPO_DIR/etc/psiphon/settings.conf" "$S12_PREFIX/etc/psiphon/settings.conf"
    cp "$REPO_DIR/sbin/psiphon-watchdogd" "$S12_PREFIX/sbin/psiphon-watchdogd"
    cp "$REPO_DIR/sbin/psiphon-watchdog" "$S12_PREFIX/sbin/psiphon-watchdog"
    cp "$REPO_DIR/bin/psiphon" "$S12_PREFIX/bin/psiphon"
    cp "$REPO_DIR/lib/"*.sh "$S12_PREFIX/lib/psiphon/0.4.0/lib/"
    printf '0.4.0\n' > "$S12_PREFIX/lib/psiphon/current"
    chmod 755 "$S12_PREFIX/sbin/psiphon-watchdogd" "$S12_PREFIX/sbin/psiphon-watchdog" "$S12_PREFIX/bin/psiphon"
}

s12_set() {
    _k=$1
    _v=$2
    awk -v k="$_k" -v v="$_v" '
        index($0, k "=") == 1 { print k "=" v; found = 1; next }
        { print }
        END { if (!found) print k "=" v }
    ' "$S12_PREFIX/etc/psiphon/settings.conf" > "$S12_PREFIX/etc/psiphon/settings.conf.tmp"
    mv -f "$S12_PREFIX/etc/psiphon/settings.conf.tmp" "$S12_PREFIX/etc/psiphon/settings.conf"
}

# ---------------------------------------------------------------------------
# A-26: --once serializes via scheduler lock and preserves watchdogd.state on rc 75
# ---------------------------------------------------------------------------
printf '\n--- A-26: watchdogd --once lock serialization and rc 75 state preservation ---\n'
make_s12_env
cat > "$S12_PREFIX/sbin/psiphon-watchdog" <<'EOF'
#!/bin/sh
printf 'ran\n' >> "$S12_CORE_LOG"
if [ -n "${S12_CORE_BLOCK:-}" ]; then
    printf 'started\n' > "$S12_CORE_STARTED"
    trap 'exit 143' TERM INT
    sleep 10 &
    wait $! 2>/dev/null || true
fi
exit "${S12_CORE_EXIT:-0}"
EOF
chmod 755 "$S12_PREFIX/sbin/psiphon-watchdog"
S12_CORE_LOG="$S12_ROOT/core.log"
S12_CORE_STARTED="$S12_ROOT/core.started"
export S12_CORE_LOG S12_CORE_STARTED

cat > "$S12_STATE/watchdogd.state" <<'EOF'
hour_start=1700000000
hour_rotations=4
backoff_stage=2
backoff_until=1700000900
next_run=1700000500
last_delay_sec=300
last_core_exit=1
last_rotation_performed=1
upstream_streak=0
ok_streak=0
ok_gen=0
updated=1700000200
EOF
cp "$S12_STATE/watchdogd.state" "$S12_ROOT/dstate.orig"

# Case 1: core exits 75 (core lock busy) -> --once exits 75 and does NOT overwrite watchdogd.state
S12_CORE_EXIT=75 PSIPHON_ROOT="$S12_ROOT" \
    "$TEST_SHELL_BIN" "$S12_PREFIX/sbin/psiphon-watchdogd" --once \
    >"$S12_ROOT/out1" 2>"$S12_ROOT/err1"
assert_rc "A-26 case1: --once propagates rc 75" 75 "$?"
assert_eq "A-26 case1: watchdogd.state untouched on rc 75" \
    "$(cat "$S12_ROOT/dstate.orig")" "$(cat "$S12_STATE/watchdogd.state")"

# Case 2: concurrent --once while another --once holds scheduler lock -> contender exits 75 immediately
rm -f "$S12_CORE_LOG" "$S12_CORE_STARTED"
S12_CORE_BLOCK=1 S12_CORE_EXIT=0 PSIPHON_ROOT="$S12_ROOT" \
    "$TEST_SHELL_BIN" "$S12_PREFIX/sbin/psiphon-watchdogd" --once \
    >"$S12_ROOT/out2a" 2>"$S12_ROOT/err2a" &
_p26=$!
wait_for_file "$S12_CORE_STARTED" 30 || true

PSIPHON_ROOT="$S12_ROOT" \
    "$TEST_SHELL_BIN" "$S12_PREFIX/sbin/psiphon-watchdogd" --once \
    >"$S12_ROOT/out2b" 2>"$S12_ROOT/err2b"
assert_rc "A-26 case2: concurrent --once exits 75 when scheduler lock is held" 75 "$?"
assert_eq "A-26 case2: core only ran once (contender did not run core)" "1" \
    "$(wc -l < "$S12_CORE_LOG" | tr -d ' \t\r\n')"
assert_eq "A-26 case2: watchdogd.state untouched by contender" \
    "$(cat "$S12_ROOT/dstate.orig")" "$(cat "$S12_STATE/watchdogd.state")"

kill -TERM "$_p26" 2>/dev/null || true
wait "$_p26" 2>/dev/null || true
rm -rf "$S12_ROOT"

# ---------------------------------------------------------------------------
# A-28: daemon mode respects WATCHDOG_ENABLED=0 and WATCHDOG_MODE=cron
# ---------------------------------------------------------------------------
printf '\n--- A-28: watchdogd daemon honors WATCHDOG_ENABLED and WATCHDOG_MODE ---\n'
make_s12_env
cat > "$S12_PREFIX/sbin/psiphon-watchdog" <<'EOF'
#!/bin/sh
printf 'ran\n' >> "$S12_CORE_LOG"
exit 0
EOF
chmod 755 "$S12_PREFIX/sbin/psiphon-watchdog"
S12_CORE_LOG="$S12_ROOT/core.log"
export S12_CORE_LOG

# Case 1: WATCHDOG_ENABLED=0 at daemon startup
s12_set WATCHDOG_ENABLED 0
s12_set WATCHDOG_MODE daemon
s12_set STARTUP_GRACE_SEC 1
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/sbin/psiphon-watchdogd" \
    >"$S12_ROOT/a28_1.out" 2>"$S12_ROOT/a28_1.err" &
_p28=$!
_w=0
while test_pid_alive "$_p28" && [ "$_w" -lt 30 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
if test_pid_alive "$_p28"; then
    kill -TERM "$_p28" 2>/dev/null || true
    wait "$_p28" 2>/dev/null || true
    fail "A-28 case1: daemon stayed running despite WATCHDOG_ENABLED=0"
else
    wait "$_p28" 2>/dev/null || true
    pass "A-28 case1: daemon exited promptly when WATCHDOG_ENABLED=0"
fi
assert_file_absent "A-28 case1: core NOT invoked when WATCHDOG_ENABLED=0" "$S12_CORE_LOG"

# Case 2: WATCHDOG_MODE=cron at daemon startup
s12_set WATCHDOG_ENABLED 1
s12_set WATCHDOG_MODE cron
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/sbin/psiphon-watchdogd" \
    >"$S12_ROOT/a28_2.out" 2>"$S12_ROOT/a28_2.err" &
_p28=$!
_w=0
while test_pid_alive "$_p28" && [ "$_w" -lt 30 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
if test_pid_alive "$_p28"; then
    kill -TERM "$_p28" 2>/dev/null || true
    wait "$_p28" 2>/dev/null || true
    fail "A-28 case2: daemon stayed running despite WATCHDOG_MODE=cron"
else
    wait "$_p28" 2>/dev/null || true
    pass "A-28 case2: daemon exited promptly when WATCHDOG_MODE=cron"
fi
assert_file_absent "A-28 case2: core NOT invoked when WATCHDOG_MODE=cron" "$S12_CORE_LOG"

# Case 3: WATCHDOG_ENABLED flipped to 0 while daemon is in initial grace
s12_set WATCHDOG_ENABLED 1
s12_set WATCHDOG_MODE daemon
s12_set STARTUP_GRACE_SEC 2
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/sbin/psiphon-watchdogd" \
    >"$S12_ROOT/a28_3.out" 2>"$S12_ROOT/a28_3.err" &
_p28=$!
wait_for_file "$S12_RUN/watchdogd.pid" 30 || true
s12_set WATCHDOG_ENABLED 0
_w=0
while test_pid_alive "$_p28" && [ "$_w" -lt 50 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
if test_pid_alive "$_p28"; then
    kill -TERM "$_p28" 2>/dev/null || true
    wait "$_p28" 2>/dev/null || true
    fail "A-28 case3: daemon stayed running after WATCHDOG_ENABLED=0 mid-flight"
else
    wait "$_p28" 2>/dev/null || true
    pass "A-28 case3: daemon exited on run_iteration after WATCHDOG_ENABLED=0"
fi
assert_file_absent "A-28 case3: core NOT invoked after WATCHDOG_ENABLED=0" "$S12_CORE_LOG"
rm -rf "$S12_ROOT"

# ---------------------------------------------------------------------------
# A-29: STABLE_CHECK_INTERVAL_SEC freshness window in bin/psiphon
# ---------------------------------------------------------------------------
printf '\n--- A-29: stable interval freshness window in psiphon status ---\n'
make_s12_env
s12_set CHECK_INTERVAL_SEC 300
s12_set RETRY_INTERVAL_SEC 60
s12_set STABLE_CHECK_INTERVAL_SEC 1800

# Create stub running processes whose argv matches supervisor, core, and watchdogd
for _stub in psiphon-supervisor psiphon-tunnel-core psiphon-watchdogd; do
    cat > "$S12_PREFIX/sbin/$_stub" <<'EOF'
#!/bin/sh
trap 'exit 0' TERM INT
while :; do sleep 10 & wait $! 2>/dev/null || true; done
EOF
    chmod 755 "$S12_PREFIX/sbin/$_stub"
done
"$S12_PREFIX/sbin/psiphon-supervisor" </dev/null >/dev/null 2>&1 &
_s29_sup=$!
"$S12_PREFIX/sbin/psiphon-tunnel-core" </dev/null >/dev/null 2>&1 &
_s29_cli=$!
"$S12_PREFIX/sbin/psiphon-watchdogd" </dev/null >/dev/null 2>&1 &
_s29_wd=$!

printf '%s\n' "$_s29_sup" > "$S12_RUN/supervisor.pid"
printf '%s\n' "$_s29_cli" > "$S12_RUN/client.pid"
printf '%s\n' "$_s29_wd" > "$S12_RUN/watchdogd.pid"
printf '5\n' > "$S12_RUN/generation"
_now=$(date +%s)
cat > "$S12_RUN/supervisor.state" <<EOF
state=running
restarts=0
last_exit=
backoff=5
started=$((_now - 2000))
client_started=$((_now - 2000))
updated=$_now
EOF
# last_check is 1000s ago: older than 300*2+60=660s, within 1800+60=1860s!
cat > "$S12_STATE/watchdog.state" <<EOF
state=OK
last_result=ok
last_reason=ok
last_error_class=none
generation=5
last_check=$((_now - 1000))
last_success=$((_now - 1000))
last_exit_ip=198.51.100.7
last_country=DE
updated=$((_now - 1000))
EOF
cat > "$S12_STATE/watchdogd.state" <<EOF
ok_streak=6
ok_gen=5
last_core_exit=0
last_delay_sec=1800
next_run=$((_now + 800))
updated=$((_now - 1000))
EOF

PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/bin/psiphon" status --kv \
    >"$S12_ROOT/a29_kv.out" 2>"$S12_ROOT/a29_kv.err"
assert_rc "A-29: status --kv exits 0" 0 "$?"
assert_eq "A-29: state is CONNECTED (not UNKNOWN) during 1800s stable interval" \
    "CONNECTED" "$(kv_get "$S12_ROOT/a29_kv.out" state)"

PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/bin/psiphon" status --strict \
    >"$S12_ROOT/a29_st.out" 2>"$S12_ROOT/a29_st.err"
assert_rc "A-29: status --strict exits 0 during 1800s stable interval" 0 "$?"

# Negative A-29 cases: stable mode INACTIVE must NOT widen freshness window!
# Case 1: STABLE_CHECK_INTERVAL_SEC=0 (disabled), stale last_delay_sec=1800 in watchdogd.state
s12_set STABLE_CHECK_INTERVAL_SEC 0
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/bin/psiphon" status --kv \
    >"$S12_ROOT/a29_off_kv.out" 2>"$S12_ROOT/a29_off_kv.err"
assert_eq "A-29 (inactive): STABLE_CHECK_INTERVAL_SEC=0 treats 1000s-old check as UNKNOWN" \
    "UNKNOWN" "$(kv_get "$S12_ROOT/a29_off_kv.out" state)"
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/bin/psiphon" status --strict \
    >"$S12_ROOT/a29_off_st.out" 2>"$S12_ROOT/a29_off_st.err"
assert_ne "A-29 (inactive): status --strict fails when STABLE_CHECK_INTERVAL_SEC=0" "0" "$?"

# Case 2: STABLE_CHECK_INTERVAL_SEC=1800, but ok_streak=3 (< 6, stable mode not active yet)
s12_set STABLE_CHECK_INTERVAL_SEC 1800
cat > "$S12_STATE/watchdogd.state" <<EOF
ok_streak=3
ok_gen=5
last_core_exit=0
last_delay_sec=1800
next_run=$((_now + 800))
updated=$((_now - 1000))
EOF
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/bin/psiphon" status --kv \
    >"$S12_ROOT/a29_low_kv.out" 2>"$S12_ROOT/a29_low_kv.err"
assert_eq "A-29 (inactive): ok_streak=3 (<6) treats 1000s-old check as UNKNOWN" \
    "UNKNOWN" "$(kv_get "$S12_ROOT/a29_low_kv.out" state)"

# Case 3: STABLE_CHECK_INTERVAL_SEC=1800, ok_streak=6, but last_core_exit=1 (not OK)
cat > "$S12_STATE/watchdogd.state" <<EOF
ok_streak=6
ok_gen=5
last_core_exit=1
last_delay_sec=1800
next_run=$((_now + 800))
updated=$((_now - 1000))
EOF
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/bin/psiphon" status --kv \
    >"$S12_ROOT/a29_err_kv.out" 2>"$S12_ROOT/a29_err_kv.err"
assert_eq "A-29 (inactive): last_core_exit=1 treats 1000s-old check as UNKNOWN" \
    "UNKNOWN" "$(kv_get "$S12_ROOT/a29_err_kv.out" state)"

# Case 4: STABLE_CHECK_INTERVAL_SEC lowered to 900 (< 1000s age, window 900+60=960s)
s12_set STABLE_CHECK_INTERVAL_SEC 900
cat > "$S12_STATE/watchdogd.state" <<EOF
ok_streak=6
ok_gen=5
last_core_exit=0
last_delay_sec=1800
next_run=$((_now + 800))
updated=$((_now - 1000))
EOF
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/bin/psiphon" status --kv \
    >"$S12_ROOT/a29_cap_kv.out" 2>"$S12_ROOT/a29_cap_kv.err"
assert_eq "A-29 (cap): lowered STABLE_CHECK_INTERVAL_SEC=900 caps window so 1000s-old check is UNKNOWN" \
    "UNKNOWN" "$(kv_get "$S12_ROOT/a29_cap_kv.out" state)"

# Restore active stable mode (STABLE_CHECK_INTERVAL_SEC=1800) for subsequent checks
s12_set STABLE_CHECK_INTERVAL_SEC 1800

# Wrong ok_gen (4 != 5) must NOT extend window -> UNKNOWN
sed 's/^ok_gen=5$/ok_gen=4/' "$S12_STATE/watchdogd.state" > "$S12_STATE/watchdogd.state.tmp"
mv -f "$S12_STATE/watchdogd.state.tmp" "$S12_STATE/watchdogd.state"
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/bin/psiphon" status --kv \
    >"$S12_ROOT/a29_gen.out" 2>"$S12_ROOT/a29_gen.err"
assert_eq "A-29: wrong ok_gen does not extend window -> UNKNOWN" \
    "UNKNOWN" "$(kv_get "$S12_ROOT/a29_gen.out" state)"

# Stopped daemon must NOT extend window -> UNKNOWN (even with ok_gen=5)
sed 's/^ok_gen=4$/ok_gen=5/' "$S12_STATE/watchdogd.state" > "$S12_STATE/watchdogd.state.tmp"
mv -f "$S12_STATE/watchdogd.state.tmp" "$S12_STATE/watchdogd.state"
kill -TERM "$_s29_wd" 2>/dev/null || true
wait "$_s29_wd" 2>/dev/null || true
PSIPHON_ROOT="$S12_ROOT" "$TEST_SHELL_BIN" "$S12_PREFIX/bin/psiphon" status --kv \
    >"$S12_ROOT/a29_stop.out" 2>"$S12_ROOT/a29_stop.err"
assert_eq "A-29: stopped daemon does not extend window -> UNKNOWN" \
    "UNKNOWN" "$(kv_get "$S12_ROOT/a29_stop.out" state)"

kill -TERM "$_s29_sup" "$_s29_cli" 2>/dev/null || true
wait "$_s29_sup" "$_s29_cli" 2>/dev/null || true
rm -rf "$S12_ROOT"

# ---------------------------------------------------------------------------
# A-40: psiphon-watchdog finish_state exits 5 on write_state failure
# ---------------------------------------------------------------------------
printf '\n--- A-40: psiphon-watchdog exits 5 when write_state fails ---\n'
make_s12_env
mkdir -p "$S12_ROOT/failmv"
cat > "$S12_ROOT/failmv/mv" <<'EOF'
#!/bin/sh
for _a in "$@"; do
    case "$_a" in
        */state/watchdog.state)
            echo "simulated mv ENOSPC on watchdog.state" >&2
            exit 1
            ;;
    esac
done
exec /bin/mv "$@"
EOF
chmod 755 "$S12_ROOT/failmv/mv"

# Seed an old OK state so watchdogd would misread it if exit code were 0..4
cat > "$S12_STATE/watchdog.state" <<'EOF'
state=OK
generation=1
rotation_performed=1
EOF

# Run psiphon-watchdog (no supervisor running -> tries finish_state LOCAL_ERROR/STARTING via write_state)
PSIPHON_ROOT="$S12_ROOT" PATH="$S12_ROOT/failmv:$PATH" \
    "$TEST_SHELL_BIN" "$S12_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S12_ROOT/a40.out" 2>"$S12_ROOT/a40.err"
assert_rc "A-40: psiphon-watchdog exits 5 when write_state fails" 5 "$?"
assert_contains "A-40: stderr reports state persistence failure" \
    "$(cat "$S12_ROOT/a40.err")" "cannot persist"
rm -rf "$S12_ROOT"

finish_tests
