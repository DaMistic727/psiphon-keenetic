#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 09 audit findings:
# - A-37: stop_process re-verifies identity before SIGKILL, fails closed if process survives,
#         preserves PID files, and restart aborts instead of launching a second instance
# - A-39: psiphon-supervisor uses monotonic uptime for backoff/terminate/stable timers (immune to wall-clock jump)
# - A-56: psiphon-run and psiphon-check-* exit with 129/130/143 on HUP/INT/TERM without continuing to verdict=ok/exec
# - A-57: psiphon-watchdogd --once preserves non-zero exit code (143) when cancelled by SIGTERM

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

# ---------------------------------------------------------------------------
# A-37: surviving process after SIGKILL fails stop, keeps PID file, aborts restart
# ---------------------------------------------------------------------------
printf '\n--- A-37: stop fails closed on surviving process and blocks restart ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0 --no-watchdog
assert_rc "A-37 prep: install 0.4.0 exits 0" 0 "$WD_RC"

_a37_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
assert_ne "A-37 prep: supervisor PID recorded" "" "$_a37_sup"

# Wrap /bin/kill (via PATH) to refuse signaling $_a37_sup, simulating a process
# stuck in uninterruptible sleep (D-state) that survives TERM and KILL.
# Note: in dash/ash, 'kill' is a shell builtin, so we test stop_process's exact
# behavior via an unkillable-pid test hook on kill OR a function harness AND test
# S99psiphon with PSIPHON_TEST_UNSTOPPABLE_PID? No — let's test the real S99psiphon
# without adding production test hooks! How? Put a small subshell that sources
# stop_process OR use a real read-only PID file test? Wait: we can also test
# real S99psiphon stop with a non-matching/real kill wrapper by testing via a
# wrapper script that defines kill() for S99psiphon!
_a37_harness="$ROOT/a37_harness.sh"
cat > "$_a37_harness" <<EOF
#!/bin/sh
sleep() { :; }
kill() {
    for _ka in "\$@"; do
        if [ "\$_ka" = "$_a37_sup" ]; then
            case "\$*" in
                *-0*) command kill "\$@"; return \$? ;;
                *) return 0 ;;
            esac
        fi
    done
    command kill "\$@"
}
. "$P3_INIT"
EOF
chmod 755 "$_a37_harness"

PSIPHON_ROOT="$ROOT" PSIPHON_INSTANCE="default" \
    PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$_a37_harness" stop </dev/null >"$ROOT/out" 2>"$ROOT/err"
_a37_stop_rc=$?
assert_ne "A-37: stop exits non-zero when supervisor survives SIGKILL" "0" "$_a37_stop_rc"
assert_file_exists "A-37: supervisor.pid preserved when supervisor survived" \
    "$P3_RUN_DIR/supervisor.pid"
assert_file_exists "A-37: supervisor.pid.start preserved when supervisor survived" \
    "$P3_RUN_DIR/supervisor.pid.start"
assert_eq "A-37: supervisor.pid still contains original PID" "$_a37_sup" \
    "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"

# Restart must abort and NOT launch a second supervisor
PSIPHON_ROOT="$ROOT" PSIPHON_INSTANCE="default" \
    PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$_a37_harness" restart </dev/null >"$ROOT/out2" 2>"$ROOT/err2"
_a37_restart_rc=$?
assert_ne "A-37: restart exits non-zero when stop failed" "0" "$_a37_restart_rc"
assert_eq "A-37: supervisor PID unchanged after aborted restart" "$_a37_sup" \
    "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"

# Identity-change test: if proc_identity changes between TERM and KILL, SIGKILL MUST NOT be sent!
_a37_id_harness="$ROOT/a37_id_harness.sh"
_a37_funcs="$ROOT/a37_funcs.sh"
sed '/^trap .ops_lock_release./,$d' "$P3_INIT" > "$_a37_funcs"
cat > "$_a37_id_harness" <<EOF
#!/bin/sh
. "$_a37_funcs"
sleep() { :; }
proc_identity() {
    if [ "\$1" = "$_a37_sup" ]; then
        _c=\$(cat "$ROOT/a37_id_calls" 2>/dev/null || echo 0)
        _c=\$((_c + 1))
        printf '%s\n' "\$_c" > "$ROOT/a37_id_calls"
        # Call 1: do_stop pid_record_read
        # Call 2: stop_process pid_record_read
        # Call 3: stop_process initial capture
        # Call 4: stop_process check before TERM
        # Call 5+: identity changed (PID reused before KILL)!
        if [ "\$_c" -le 4 ]; then
            printf 'linux:1000\n'
        else
            printf 'linux:9999\n'
        fi
        return 0
    fi
    printf 'linux:5000\n'
}
kill() {
    printf '%s\n' "\$*" >> "$ROOT/a37_kill.log"
    case "\$*" in
        *-0*) command kill "\$@"; return \$? ;;
        *) return 0 ;;
    esac
}
do_stop
EOF
# Align stored start token with initial mock proc_identity
printf 'linux:1000\n' > "$P3_RUN_DIR/supervisor.pid.start"
printf '0\n' > "$ROOT/a37_id_calls"
: > "$ROOT/a37_kill.log"
PSIPHON_ROOT="$ROOT" PSIPHON_INSTANCE="default" \
    PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$_a37_id_harness" </dev/null >"$ROOT/out3" 2>"$ROOT/err3"
assert_ne "A-37: stop refuses SIGKILL when proc_identity changed" "0" "$?"
assert_contains "A-37: -TERM was attempted before identity changed" \
    "$(cat "$ROOT/a37_kill.log")" "-TERM $_a37_sup"
assert_not_contains "A-37: no -KILL sent after proc_identity changed" \
    "$(cat "$ROOT/a37_kill.log")" "KILL"

# Cleanly stop the real service (restore real identity token first or kill directly)
p3_stop_service
kill -KILL "$_a37_sup" 2>/dev/null || true

# ---------------------------------------------------------------------------
# A-39: supervisor backoff timer uses monotonic uptime, immune to wall-clock jump
# ---------------------------------------------------------------------------
printf '\n--- A-39: supervisor backoff immune to backward wall-clock jump ---\n'
_a39_root=$(mktemp -d "${TMPDIR:-/tmp}/a39.XXXXXX")
mkdir -p "$_a39_root/opt/etc/psiphon" "$_a39_root/opt/sbin" \
         "$_a39_root/tmp/psiphon/run" "$_a39_root/tmp/psiphon/log" "$_a39_root/bin"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_a39_root/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/sbin/psiphon-supervisor" "$_a39_root/opt/sbin/psiphon-supervisor"
chmod 755 "$_a39_root/opt/sbin/psiphon-supervisor"

# Stub date: returns 1700005000 initially, then jumps BACKWARD by 3600s once marker appears!
_a39_jump="$_a39_root/jump_now"
_a39_uptime="$_a39_root/uptime"
printf '100.00 100.00\n' > "$_a39_uptime"
cat > "$_a39_root/bin/date" <<EOF
#!/bin/sh
if [ "\${1:-}" = "+%s" ]; then
    if [ -f "$_a39_jump" ]; then
        printf '1700001400\n'
    else
        printf '1700005000\n'
    fi
    exit 0
fi
exec /bin/date "\$@"
EOF
chmod 755 "$_a39_root/bin/date"

# Stub psiphon-run: 1st launch triggers wall-clock backward jump and exits 1;
# 2nd launch records gen2 marker and sleeps until TERM.
_a39_runs="$_a39_root/runs.log"
cat > "$_a39_root/opt/sbin/psiphon-run" <<EOF
#!/bin/sh
printf 'run\n' >> "$_a39_runs"
_cnt=\$(wc -l < "$_a39_runs" | tr -d ' \t\r\n')
if [ "\$_cnt" -eq 1 ]; then
    : > "$_a39_jump"
    exit 1
fi
trap 'exit 0' TERM INT
while :; do
    sleep 10 &
    wait \$! 2>/dev/null || true
done
EOF
chmod 755 "$_a39_root/opt/sbin/psiphon-run"

# Background monotonic uptime ticker (+1s every 1s)
(
    _u=100
    while [ "$_u" -lt 130 ]; do
        sleep 1
        _u=$((_u + 1))
        printf '%s.00 %s.00\n' "$_u" "$_u" > "$_a39_uptime.tmp" && mv -f "$_a39_uptime.tmp" "$_a39_uptime"
    done
) &
_a39_ticker=$!

PSIPHON_ROOT="$_a39_root" PSIPHON_UPTIME_FILE="$_a39_uptime" \
    PATH="$_a39_root/bin:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$_a39_root/opt/sbin/psiphon-supervisor" \
    </dev/null >"$_a39_root/sup.out" 2>"$_a39_root/sup.err" &
_a39_sup=$!

# Backoff is 5s; even though wall clock jumped back 3600s, gen 2 must launch within 10s!
_a39_w=0
_a39_got2=0
while [ "$_a39_w" -lt 100 ]; do
    if [ -r "$_a39_runs" ] && [ "$(wc -l < "$_a39_runs" | tr -d ' \t\r\n')" -ge 2 ]; then
        _a39_got2=1
        break
    fi
    sleep 0.1 2>/dev/null || sleep 1
    _a39_w=$((_a39_w + 1))
done
assert_eq "A-39: supervisor restarted after 5s backoff despite -3600s wall-clock jump" "1" "$_a39_got2"

kill -TERM "$_a39_sup" 2>/dev/null || true
wait "$_a39_sup" 2>/dev/null || true
kill -KILL "$_a39_ticker" 2>/dev/null || true
wait "$_a39_ticker" 2>/dev/null || true
rm -rf "$_a39_root"

# ---------------------------------------------------------------------------
# A-56: SIGTERM terminates check helpers and psiphon-run with 143 (no verdict=ok)
# ---------------------------------------------------------------------------
printf '\n--- A-56: SIGTERM aborts check helpers and psiphon-run cleanly with 143 ---\n'
_a56_root=$(mktemp -d "${TMPDIR:-/tmp}/a56.XXXXXX")
mkdir -p "$_a56_root/bin" "$_a56_root/tmp"
cat > "$_a56_root/bin/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$$" > "$A56_CURL_STARTED"
trap 'exit 143' TERM INT
sleep 4 &
wait $! 2>/dev/null || true
printf '200'
exit 0
EOF
chmod 755 "$_a56_root/bin/curl"

for _helper in custom youtube gemini; do
    A56_CURL_STARTED="$_a56_root/curl_started_$_helper"
    export A56_CURL_STARTED
    rm -f "$A56_CURL_STARTED" "$_a56_root/out_$_helper"
    case "$_helper" in
        custom)
            TMPDIR="$_a56_root/tmp" PATH="$_a56_root/bin:$BASE_PATH" \
                "$TEST_SHELL_BIN" "$REPO_DIR/sbin/psiphon-check-custom" \
                --socks 127.0.0.1:10810 --url https://example.invalid/ok \
                --expect-code 200 --timeout 15 --rotate 0 \
                >"$_a56_root/out_$_helper" 2>"$_a56_root/err_$_helper" &
            ;;
        youtube)
            TMPDIR="$_a56_root/tmp" PATH="$_a56_root/bin:$BASE_PATH" \
                "$TEST_SHELL_BIN" "$REPO_DIR/sbin/psiphon-check-youtube" \
                --socks 127.0.0.1:10810 --timeout 15 \
                >"$_a56_root/out_$_helper" 2>"$_a56_root/err_$_helper" &
            ;;
        gemini)
            TMPDIR="$_a56_root/tmp" PATH="$_a56_root/bin:$BASE_PATH" \
                "$TEST_SHELL_BIN" "$REPO_DIR/sbin/psiphon-check-gemini" \
                --socks 127.0.0.1:10810 --gemini 1 --timeout 15 \
                >"$_a56_root/out_$_helper" 2>"$_a56_root/err_$_helper" &
            ;;
    esac
    _hp=$!
    wait_for_file "$A56_CURL_STARTED" 30 || true
    kill -TERM "$_hp" 2>/dev/null || true
    wait "$_hp"
    _hrc=$?
    assert_rc "A-56 ($_helper): SIGTERM exits 143" 143 "$_hrc"
    assert_not_contains "A-56 ($_helper): no verdict=ok printed after SIGTERM" \
        "$(cat "$_a56_root/out_$_helper" 2>/dev/null)" "verdict=ok"
    _left_tmp=$(find "$_a56_root/tmp" -mindepth 1 -maxdepth 1 2>/dev/null || true)
    assert_eq "A-56 ($_helper): WORK_DIR cleaned up on SIGTERM" "" "$_left_tmp"
done

# psiphon-run trap check: slow awk receives SIGTERM -> must NOT publish config or exec binary
mkdir -p "$_a56_root/runtest/opt/etc/psiphon" "$_a56_root/runtest/opt/sbin" \
         "$_a56_root/runtest/opt/var/lib/psiphon/data" "$_a56_root/runtest/tmp"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_a56_root/runtest/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/etc/psiphon/psiphon.config.in" "$_a56_root/runtest/opt/etc/psiphon/psiphon.config.in"
cat > "$_a56_root/runtest/opt/sbin/psiphon-tunnel-core" <<'EOF'
#!/bin/sh
printf 'EXECUTED\n' > "$A56_RUN_EXEC"
exit 0
EOF
chmod 755 "$_a56_root/runtest/opt/sbin/psiphon-tunnel-core"
cat > "$_a56_root/bin/awk" <<'EOF'
#!/bin/sh
printf '%s\n' "$$" > "$A56_AWK_STARTED"
sleep 3
exec /usr/bin/awk "$@"
EOF
chmod 755 "$_a56_root/bin/awk"
A56_RUN_EXEC="$_a56_root/run_exec.marker"
A56_AWK_STARTED="$_a56_root/awk_started.marker"
export A56_RUN_EXEC A56_AWK_STARTED
PSIPHON_ROOT="$_a56_root/runtest" PATH="$_a56_root/bin:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/sbin/psiphon-run" \
    >"$_a56_root/run.out" 2>"$_a56_root/run.err" &
_rp56=$!
wait_for_file "$A56_AWK_STARTED" 30 || true
kill -TERM "$_rp56" 2>/dev/null || true
wait "$_rp56"
_rrc56=$?
assert_rc "A-56 (psiphon-run): SIGTERM during render exits 143" 143 "$_rrc56"
assert_file_absent "A-56 (psiphon-run): binary NOT executed after SIGTERM" "$A56_RUN_EXEC"
assert_file_absent "A-56 (psiphon-run): psiphon.config NOT published after SIGTERM" \
    "$_a56_root/runtest/opt/etc/psiphon/psiphon.config"
rm -rf "$_a56_root"

# ---------------------------------------------------------------------------
# A-57: watchdogd --once preserves non-zero exit code (143) on SIGTERM
# ---------------------------------------------------------------------------
printf '\n--- A-57: watchdogd --once preserves exit 143 on SIGTERM ---\n'
_a57_root=$(mktemp -d "${TMPDIR:-/tmp}/a57.XXXXXX")
mkdir -p "$_a57_root/opt/etc/psiphon" "$_a57_root/opt/sbin" \
         "$_a57_root/tmp/psiphon/run" "$_a57_root/tmp/psiphon/state"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_a57_root/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/sbin/psiphon-watchdogd" "$_a57_root/opt/sbin/psiphon-watchdogd"
chmod 755 "$_a57_root/opt/sbin/psiphon-watchdogd"
cat > "$_a57_root/opt/sbin/psiphon-watchdog" <<'EOF'
#!/bin/sh
trap 'printf "TERM\n" > "$A57_CHILD_TERM"; exit 143' TERM INT
printf 'started\n' > "$A57_CHILD_STARTED"
while :; do
    sleep 1 &
    wait $! 2>/dev/null || true
done
EOF
chmod 755 "$_a57_root/opt/sbin/psiphon-watchdog"

A57_CHILD_STARTED="$_a57_root/started"
A57_CHILD_TERM="$_a57_root/term"
export A57_CHILD_STARTED A57_CHILD_TERM

PSIPHON_ROOT="$_a57_root" "$TEST_SHELL_BIN" "$_a57_root/opt/sbin/psiphon-watchdogd" --once \
    >"$_a57_root/out" 2>"$_a57_root/err" &
_a57_pid=$!
wait_for_file "$A57_CHILD_STARTED" 30 || true
kill -TERM "$_a57_pid" 2>/dev/null || true
wait "$_a57_pid"
_a57_rc=$?
assert_file_exists "A-57: child watchdog received SIGTERM" "$A57_CHILD_TERM"
assert_rc "A-57: watchdogd --once exited 143 (not 0) on SIGTERM" 143 "$_a57_rc"
rm -rf "$_a57_root"

finish_tests
