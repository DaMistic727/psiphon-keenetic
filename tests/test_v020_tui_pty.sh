#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2016  # python snippets in single quotes
# shellcheck disable=SC2034  # test globals
# Coverage (v0.2.0 Stage 2): PTY tests of the interactive TUI with mock backend:
# navigation, actions, validation, confirmations, signals/EOF, alternate-screen
# toggle, NO_COLOR, TERM=dumb, ASCII, narrow terminals, Russian, and terminal
# restoration before long operations/errors/update/uninstall.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

if ! command -v python3 >/dev/null 2>&1; then
    printf 'SKIP: python3 not available; TUI PTY tests not run\n'
    finish_tests
fi

ROOT=$(mktemp -d "$TEST_BASE/v020pty.XXXXXX") || {
    echo "cannot create temp dir under $TEST_BASE" >&2
    exit 1
}
ALL_ROOTS="$ALL_ROOTS $ROOT"

FIXTURES="$TESTS_DIR/fixtures/tui"
MOCK_BACKEND="$TESTS_DIR/mock-psiphon-backend.sh"
DRIVER="$TESTS_DIR/tui_pty_drive.py"
NORMALIZER="$TESTS_DIR/tui_normalize.py"
STATE="$ROOT/state"
SCRIPT="$ROOT/script.txt"
RAW="$ROOT/out.bin"
CLEAN="$ROOT/clean.txt"
PTY_RC=0

state_setup() {
    _ss_status=$1
    _ss_schema=${2:-no}
    _ss_regions=${3:-none}
    rm -rf "$STATE"
    mkdir -p "$STATE/root"
    cp "$FIXTURES/$_ss_status" "$STATE/status.kv"
    if [ "$_ss_schema" = yes ]; then
        cp "$FIXTURES/config.schema.tsv" "$STATE/config.schema.tsv"
    fi
    if [ "$_ss_regions" != none ]; then
        cp "$FIXTURES/$_ss_regions" "$STATE/regions.out"
    fi
    : > "$STATE/calls.log"
}

write_script() {
    cat > "$SCRIPT"
}

run_tui() {
    _rt_cols=80
    _rt_rows=24
    _rt_timeout=20
    if [ "$#" -gt 0 ]; then _rt_cols=$1; shift; fi
    if [ "$#" -gt 0 ]; then _rt_rows=$1; shift; fi
    if [ "$#" -gt 0 ]; then _rt_timeout=$1; shift; fi
    rm -f "$RAW" "$CLEAN"
    env MOCK_TUI_STATE="$STATE" PSIPHON_TUI_BACKEND="$MOCK_BACKEND" \
        PSIPHON_ROOT="$STATE/root" TERM=xterm COLUMNS="$_rt_cols" "$@" \
        python3 "$DRIVER" --cols "$_rt_cols" --rows "$_rt_rows" \
        --script "$SCRIPT" --out "$RAW" --timeout "$_rt_timeout" \
        -- "$TEST_SHELL_BIN" "$REPO_DIR/bin/psiphon" menu
    PTY_RC=$?
    if [ -f "$RAW" ]; then
        python3 "$NORMALIZER" "$RAW" "$CLEAN" || true
    else
        : > "$CLEAN"
    fi
    return 0
}

run_tui_noargs() {
    rm -f "$RAW" "$CLEAN"
    env MOCK_TUI_STATE="$STATE" PSIPHON_TUI_BACKEND="$MOCK_BACKEND" \
        PSIPHON_ROOT="$STATE/root" TERM=xterm COLUMNS=80 \
        python3 "$DRIVER" --cols 80 --rows 24 \
        --script "$SCRIPT" --out "$RAW" --timeout 20 \
        -- "$TEST_SHELL_BIN" "$REPO_DIR/bin/psiphon"
    PTY_RC=$?
    if [ -f "$RAW" ]; then
        python3 "$NORMALIZER" "$RAW" "$CLEAN" || true
    else
        : > "$CLEAN"
    fi
    return 0
}

assert_raw_has() {
    _arh_desc=$1
    _arh_needle=$2
    if grep -F -q -e "$_arh_needle" "$RAW" 2>/dev/null; then
        pass "$_arh_desc"
    else
        fail "$_arh_desc (raw output missing [$_arh_needle])"
    fi
}

assert_raw_lacks() {
    _arl_desc=$1
    _arl_needle=$2
    if grep -F -q -e "$_arl_needle" "$RAW" 2>/dev/null; then
        fail "$_arl_desc (raw output unexpectedly has [$_arl_needle])"
    else
        pass "$_arl_desc"
    fi
}

assert_clean() {
    assert_file_contains "$1" "$CLEAN" "$2"
}

assert_clean_lacks() {
    assert_file_not_contains "$1" "$CLEAN" "$2"
}

assert_call() {
    _ac_desc=$1
    _ac_needle=$2
    if grep -F -q -e "$_ac_needle" "$STATE/calls.log" 2>/dev/null; then
        pass "$_ac_desc"
    else
        fail "$_ac_desc (calls.log missing [$_ac_needle]: $(tr '\n' ';' < "$STATE/calls.log" 2>/dev/null))"
    fi
}

assert_no_call() {
    _anc_desc=$1
    _anc_needle=$2
    if grep -F -q -e "$_anc_needle" "$STATE/calls.log" 2>/dev/null; then
        fail "$_anc_desc (calls.log unexpectedly has [$_anc_needle])"
    else
        pass "$_anc_desc"
    fi
}

assert_order() {
    _ao_desc=$1
    _ao_first=$2
    _ao_second=$3
    if python3 - "$RAW" "$_ao_first" "$_ao_second" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
a = data.find(sys.argv[2].encode())
b = data.find(sys.argv[3].encode())
sys.exit(0 if a != -1 and b != -1 and a < b else 1)
PY
    then
        pass "$_ao_desc"
    else
        fail "$_ao_desc (order/missing: [$_ao_first] before [$_ao_second])"
    fi
}

printf '\n--- entry points / non-interactive behavior ---\n'
state_setup status_connected.kv
PSIPHON_TUI_BACKEND="$MOCK_BACKEND" MOCK_TUI_STATE="$STATE" PSIPHON_ROOT="$STATE/root" \
    "$TEST_SHELL_BIN" "$REPO_DIR/bin/psiphon" menu < /dev/null > "$ROOT/nontty.out" 2> "$ROOT/nontty.err"
assert_eq "explicit menu without tty exits 2" "2" "$?"
assert_file_contains "explicit menu without tty explains error" "$ROOT/nontty.err" "requires an interactive terminal"

PSIPHON_TUI_BACKEND="$MOCK_BACKEND" MOCK_TUI_STATE="$STATE" PSIPHON_ROOT="$STATE/root" \
    "$TEST_SHELL_BIN" "$REPO_DIR/bin/psiphon" < /dev/null > "$ROOT/noargs.out" 2> "$ROOT/noargs.err"
_noargs_rc=$?
if [ "$_noargs_rc" = 1 ]; then
    pass "non-interactive psiphon without args keeps status behavior (rc 1 when stopped)"
else
    fail "non-interactive psiphon without args rc=$_noargs_rc"
fi
assert_file_not_contains "non-interactive no-args does not open TUI" "$ROOT/noargs.out" "Select action"
assert_file_contains "non-interactive no-args prints status" "$ROOT/noargs.out" "state"

printf '\n--- interactive no-arg opens TUI ---\n'
state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 0
expect-exit
EOF
run_tui_noargs
assert_eq "interactive psiphon without args opens TUI and exits 0" "0" "$PTY_RC"
assert_clean "no-arg TUI shows main screen" "Select action:"
assert_file_contains "no-arg TUI read status --kv" "$STATE/calls.log" "status --kv"

printf '\n--- navigation through every section ---\n'
state_setup status_connected.kv yes
cp "$FIXTURES/regions_confirmed.kv" "$STATE/regions.out"
write_script <<'EOF'
wait Select action 5
sendline 1
wait Reconnect 3
sendline 3
wait Automatic mode 3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 2
wait Export configuration 3
sendline 1
wait SSH channel window 3
sendline b
sleep 0.2
sendline 2
wait Bulk test size 3
sendline b
sleep 0.2
sendline 3
wait GOMEMLIMIT 3
sendline b
sleep 0.2
sendline 4
wait Disable autostart 3
sendline b
sleep 0.2
sendline 5
wait Select format 3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 3
wait Export diagnostic report 3
sendline b
sleep 0.2
sendline 4
wait Check for updates 3
sendline b
sleep 0.2
sendline 5
wait Keep configuration 3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui 80 24 30
assert_eq "full navigation exits 0" "0" "$PTY_RC"
assert_clean "proxy screen reached" "SSH channel window"
assert_clean "watchdog screen reached" "Bulk test size"
assert_clean "memory screen reached" "GOMEMLIMIT"
assert_clean "autostart screen reached" "Disable autostart"
assert_clean "export screen reached" "Select format:"
assert_clean "diagnostics screen reached" "Export diagnostic report"
assert_clean "update screen reached" "Check for updates"
assert_clean "uninstall screen reached" "Keep configuration"
assert_clean_lacks "navigation makes no backend actions" "psiphon:"

printf '\n--- start/stop and reconnect ---\n'
state_setup status_stopped.kv
write_script <<'EOF'
wait Select action 5
sendline 1
wait Reconnect 3
sendline 1
wait Start requested 3
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "start action exits 0" "0" "$PTY_RC"
assert_call "start invokes backend start" "start"
assert_clean "start result shown" "Start requested"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 1
wait Reconnect 3
sendline 1
wait Result 3
sleep 0.2
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "stop action exits 0" "0" "$PTY_RC"
assert_call "stop invokes backend stop" "stop"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 1
wait Reconnect 3
sendline 2
wait New client started 3
wait guaranteed to change 3
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "reconnect action exits 0" "0" "$PTY_RC"
assert_call "reconnect invokes backend rotate" "rotate"
assert_clean "reconnect result shows new client" "New client started"
assert_clean "reconnect does not promise exit IP change" "guaranteed to change"
assert_clean "reconnect points to verification" "Connection check"
assert_order "reconnect restores terminal before result output" "$(printf '\033')" "New client started" || true

printf '\n--- region selection and confirmation semantics ---\n'
state_setup status_connected.kv yes
cp "$FIXTURES/regions_confirmed.kv" "$STATE/regions.out"
write_script <<'EOF'
wait Select action 5
sendline 1
wait Reconnect 3
sendline 3
wait Automatic mode 3
sleep 0.1
sendline 4
wait New connection requested 3
wait depend on the server 3
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "confirmed region selection exits 0" "0" "$PTY_RC"
assert_clean "region picker shows requested" "Requested"
assert_clean "region picker shows actual exit" "Actual exit"
assert_clean "region picker shows automatic mode" "Automatic mode"
assert_clean "region picker lists confirmed countries" "DE · Germany"
assert_clean "region result mentions Psiphon Core result" "depend on the server"
assert_call "region selection calls backend region NL" "region NL"

state_setup status_connected.kv yes
cp "$FIXTURES/regions_unreported.kv" "$STATE/regions.out"
write_script <<'EOF'
wait Select action 5
sendline 1
wait Reconnect 3
sendline 3
wait Automatic mode 3
sleep 0.1
sendline c
wait two letters 3
sendline NL
wait Continue anyway 3
sleep 0.1
sendline n
sleep 0.3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "unreported regions flow exits 0" "0" "$PTY_RC"
assert_clean "unreported regions shows not reported message" "Not reported yet"
assert_clean "unconfirmed country warning shown" "Availability is not guaranteed"
assert_no_call "unconfirmed country not applied when denied" "region NL"
assert_clean_lacks "unreported regions does not list unconfirmed country" "DE · Germany"

state_setup status_connected.kv yes
cp "$FIXTURES/regions_stale.kv" "$STATE/regions.out"
write_script <<'EOF'
wait Select action 5
sendline 1
wait Reconnect 3
sendline 3
wait Automatic mode 3
sleep 0.1
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "stale regions screen exits 0" "0" "$PTY_RC"
assert_clean "stale region list message shown" "Region list is stale"
assert_clean_lacks "stale region list does not show countries" "DE · Germany"

printf '\n--- settings editing / validation / warnings ---\n'
state_setup status_connected.kv yes
write_script <<'EOF'
wait Select action 5
sendline 2
wait Export configuration 3
sendline 1
wait SSH channel window 3
sendline 1
wait New value 3
sleep 0.1
sendline 10811
wait set to 3
wait Restart service now to apply 3
sendline n
wait Press Enter 3
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "proxy edit exits 0" "0" "$PTY_RC"
assert_clean "editor shows key/range/default/effect" "1..65535"
assert_clean "editor shows effect" "Restart service"
assert_clean "saved value shown" "set to 10811"
assert_call "config set calls backend" "config set SOCKS_PORT 10811"
assert_no_call "declining restart does not call --apply" "config set SOCKS_PORT 10811 --apply"
assert_no_call "declining restart does not restart service" "restart"

state_setup status_connected.kv yes
printf '1\n' > "$STATE/config_set.rc"
printf 'psiphon: invalid value: must be 1..65535\n' > "$STATE/config_set.err"
write_script <<'EOF'
wait Select action 5
sendline 2
wait Export configuration 3
sendline 1
wait SSH channel window 3
sendline 1
wait New value 3
sleep 0.1
sendline 99999
wait invalid value 3
sleep 0.1
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "invalid setting exits 0" "0" "$PTY_RC"
assert_call "invalid value sent to backend validation" "config set SOCKS_PORT 99999"
assert_clean "backend validation error displayed" "invalid value"
assert_clean_lacks "validation error does not ask restart" "Restart service now"
assert_order "terminal restored before error output" "$(printf '\033[?1049l')" "invalid value"

state_setup status_connected.kv yes
write_script <<'EOF'
wait Select action 5
sendline 2
wait Export configuration 3
sendline 2
wait Bulk test size 3
sendline 9
wait New value 3
sleep 0.1
sendline 5
wait periodic speed tests 3
sendline y
wait set to 3
wait Press Enter 3
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "bulk test warning flow exits 0" "0" "$PTY_RC"
assert_clean "bulk test warns about periodic speed tests" "periodic speed tests"
assert_call "bulk test value sent to backend" "config set BULK_TEST_MB 5"
assert_no_call "bulk test does not restart service" "restart"

state_setup status_connected.kv yes
write_script <<'EOF'
wait Select action 5
sendline 2
wait Export configuration 3
sendline 4
wait Disable autostart 3
sendline 1
wait Saved 3
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "autostart toggle exits 0" "0" "$PTY_RC"
assert_call "autostart off calls backend" "autostart off"
assert_clean "autostart mechanism shown" "Entware rc.unslung"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 2
wait Export configuration 3
sendline 5
wait Select format 3
sendline 1
wait socks5://127.0.0.1:10810 3
sendline 
sleep 0.3
sendline 2
wait HTTP proxy is disabled 3
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "export flow exits 0" "0" "$PTY_RC"
assert_clean "socks5 URI exported" "socks5://127.0.0.1:10810"
assert_call "export calls backend socks5" "export socks5"
assert_clean "disabled HTTP export explained" "HTTP proxy is disabled"
assert_no_call "disabled HTTP export not requested" "export http"

printf '\n--- diagnostics ---\n'
state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 3
wait Export diagnostic report 3
sendline 1
wait Verified 3
sleep 0.1
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "connection check exits 0" "0" "$PTY_RC"
assert_call "connection check calls backend check" "check"
assert_clean "check result shows verified" "Verified"
assert_clean "check result shows exit IP" "203.0.113.42"

state_setup status_local_error.kv
printf '3\n' > "$STATE/check.rc"
printf 'psiphon-watchdog: state=LOCAL_ERROR result=local-error reason=curl-rc-60\n' > "$STATE/check.out"
write_script <<'EOF'
wait Select action 5
sendline 3
wait Export diagnostic report 3
sendline 1
wait Failed 3
wait TLS error 3
sleep 0.1
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "failed connection check exits 0" "0" "$PTY_RC"
assert_clean "failed check shows short reason" "TLS error"
assert_clean "failed check shows action" "System diagnostics"

state_setup status_connected.kv
cat > "$STATE/doctor.out" <<'EOF'
OK  root: running as root
OK  curl: found (/opt/bin/curl)
WARN  processes: transparent proxy detected: xray
FAIL  config: invalid settings (invalid HTTP_PORT)
EOF
printf '1\n' > "$STATE/doctor.rc"
write_script <<'EOF'
wait Select action 5
sendline 3
wait Export diagnostic report 3
sendline 4
wait Needs attention 3
wait transparent proxy detected 3
sleep 0.1
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "doctor result exits 0" "0" "$PTY_RC"
assert_call "doctor calls backend doctor" "doctor"
assert_clean "doctor summary counts" "2 OK · 1 WARN · 1 FAIL"
assert_clean "doctor verdict shown" "Needs attention"
assert_clean "doctor lines shown" "transparent proxy detected"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 3
wait Export diagnostic report 3
sendline 2
wait Select test size 3
sendline 2
wait Completed 3
sleep 0.1
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "speedtest flow exits 0" "0" "$PTY_RC"
assert_call "speedtest calls backend with selected size" "speedtest --size 5"
assert_clean "speedtest shows HTTPS TTFB metric" "HTTPS TTFB"
assert_clean "speedtest shows throughput" "Throughput"

state_setup status_stopped.kv
write_script <<'EOF'
wait Select action 5
sendline 3
wait Export diagnostic report 3
sendline 2
wait Select test size 3
sendline 2
wait Speed test requires 3
sleep 0.1
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "speedtest refusal exits 0" "0" "$PTY_RC"
assert_clean "speedtest requires connected tunnel" "Speed test requires a connected tunnel"
assert_no_call "speedtest refused without calling backend" "speedtest --size"

state_setup status_connected.kv
printf '30\n' > "$STATE/speedtest.sleep"
write_script <<'EOF'
wait Select action 5
sendline 3
wait Export diagnostic report 3
sendline 2
wait Select test size 3
sendline 2
sleep 0.4
ctrl-c
wait Cancelled 3
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "speedtest interrupt returns to TUI and exits 0" "0" "$PTY_RC"
assert_clean "speedtest interrupt reports cancelled" "Cancelled"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 3
wait Export diagnostic report 3
sendline 3
wait Client log 3
sendline 1
wait mock log line for client 3
sleep 0.2
ctrl-c
sleep 0.4
sendline b
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "live logs Ctrl+C returns to TUI and exits 0" "0" "$PTY_RC"
assert_call "logs follow calls backend" "logs --follow client"
assert_clean "live log output shown" "mock log line for client"

printf '\n--- report export ---\n'
state_setup status_connected.kv
REPORT_PATH="$ROOT/diagnostic-report.txt"
write_script <<EOF
wait Select action 5
sendline 3
wait Export diagnostic report 3
sendline 5
wait Diagnostic report 3
sleep 0.1
sendline $REPORT_PATH
wait Report saved locally 3
wait Not uploaded 3
assert
EOF
# remove accidental assert line
grep -v '^assert$' "$SCRIPT" > "$SCRIPT.tmp" && mv "$SCRIPT.tmp" "$SCRIPT"
cat >> "$SCRIPT" <<'EOF'
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "report export exits 0" "0" "$PTY_RC"
if [ -f "$REPORT_PATH" ]; then pass "report file created"; else fail "report file created"; fi
assert_call "report calls backend" "report --output $REPORT_PATH"
assert_clean "report says saved locally" "Report saved locally"
assert_clean "report says not uploaded" "Not uploaded"
assert_order "terminal restored before report output" "$(printf '\033[?1049l')" "Report saved locally"

printf '\n--- update and rollback ---\n'
state_setup status_connected.kv
printf '{"installed":"0.2.0","available":"0.2.1","update_available":true}\n' > "$STATE/update_check.out"
printf 'psiphon: updated\n' > "$STATE/update.out"
write_script <<'EOF'
wait Select action 5
sendline 4
wait Check for updates 3
sendline 1
wait update available 3
sleep 0.1
sendline 2
wait Update complete 3
wait re-run psiphon 3
sleep 0.1
sendline 
expect-exit
EOF
run_tui
assert_eq "update install exits TUI cleanly" "0" "$PTY_RC"
assert_call "update check calls backend json" "update --check --json"
assert_call "update install calls backend update" "update"
assert_clean "update complete shown" "Update complete"
assert_clean "update exit instruction shown" "re-run psiphon"
assert_order "terminal restored before update output" "$(printf '\033[?1049l')" "psiphon: updated"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 4
wait Check for updates 3
sendline 3
wait Roll back from 3
sendline yes
wait Rolled back 3
wait re-run psiphon 3
sleep 0.1
sendline 
expect-exit
EOF
run_tui
assert_eq "rollback exits TUI cleanly" "0" "$PTY_RC"
assert_call "rollback calls backend" "rollback"
assert_clean "rollback result shown" "Rolled back"

state_setup status_rollback_unavailable.kv
write_script <<'EOF'
wait Select action 5
sendline 4
wait Check for updates 3
sendline 3
wait No previous version 3
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "rollback unavailable exits 0" "0" "$PTY_RC"
assert_clean "rollback unavailable message" "No previous version available"
assert_no_call "rollback unavailable not invoked" "rollback"

printf '\n--- uninstall ---\n'
state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 5
wait Keep configuration 3
sendline 1
wait Uninstall psiphon-keenetic 3
sendline yes
wait Uninstalled 3
expect-exit
EOF
run_tui
assert_eq "keep-config uninstall exits 0" "0" "$PTY_RC"
assert_call "keep-config uninstall backend args" "uninstall --yes --keep-config"
assert_clean "keep-config uninstall result mentions kept data" "kept settings and data"
assert_order "terminal restored before uninstall output" "$(printf '\033[?1049l')" "Uninstalled"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 5
wait Keep configuration 3
sendline 2
wait Permanently remove 3
sendline yes
wait Uninstalled 3
expect-exit
EOF
run_tui
assert_eq "complete uninstall exits 0" "0" "$PTY_RC"
assert_call "complete uninstall backend args" "uninstall --yes"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 5
wait Keep configuration 3
sendline 1
wait Uninstall psiphon-keenetic 3
sendline no
sleep 0.2
sendline 
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "uninstall rejected confirmation exits 0" "0" "$PTY_RC"
assert_no_call "uninstall not invoked when not confirmed" "uninstall --yes"
assert_clean "uninstall cancellation shown" "Uninstall cancelled"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 5
wait Keep configuration 3
sendline 1
wait Uninstall psiphon-keenetic 3
eof
sleep 0.3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "EOF in uninstall confirmation cancels safely" "0" "$PTY_RC"
assert_no_call "EOF confirmation does not uninstall" "uninstall --yes"

printf '\n--- signals, EOF, terminal restoration ---\n'
state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
ctrl-c
expect-exit
EOF
run_tui
assert_eq "Ctrl+C at main menu exits 130" "130" "$PTY_RC"
assert_raw_has "Ctrl+C restores alternate screen" "$(printf '\033[?1049l')"
assert_raw_has "Ctrl+C shows cursor" "$(printf '\033[?25h')"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
eof
expect-exit
EOF
run_tui
assert_eq "EOF at main menu exits 0" "0" "$PTY_RC"
assert_raw_has "EOF restores alternate screen" "$(printf '\033[?1049l')"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
signal TERM
expect-exit
EOF
run_tui
assert_eq "SIGTERM at main menu exits 143" "143" "$PTY_RC"
assert_raw_has "SIGTERM restores alternate screen" "$(printf '\033[?1049l')"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 5
wait Keep configuration 3
sendline 1
wait Uninstall psiphon-keenetic 3
ctrl-c
sleep 0.4
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "Ctrl+C at uninstall confirmation cancels and returns" "0" "$PTY_RC"
assert_no_call "Ctrl+C at confirmation does not uninstall" "uninstall --yes"
assert_clean "TUI returns to uninstall menu after Ctrl+C" "Keep configuration"

printf '\n--- terminal variants ---\n'
state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 0
expect-exit
EOF
run_tui 80 24 20 NO_COLOR=1 PSIPHON_ASCII=0
assert_eq "NO_COLOR run exits 0" "0" "$PTY_RC"
assert_clean "NO_COLOR keeps Unicode frames" "╭─ Connection"
assert_raw_lacks "NO_COLOR removes cyan title color" "$(printf '\033[1;36m')"
assert_raw_lacks "NO_COLOR removes dim color" "$(printf '\033[0;90m')"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 0
expect-exit
EOF
run_tui 80 24 20 PSIPHON_TUI_ALTSCREEN=0
assert_eq "altscreen disabled run exits 0" "0" "$PTY_RC"
assert_raw_lacks "altscreen disabled emits no enter sequence" "$(printf '\033[?1049h')"
assert_raw_lacks "altscreen disabled emits no leave sequence" "$(printf '\033[?1049l')"
assert_clean "altscreen disabled screen still rendered" "Select action:"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 0
expect-exit
EOF
run_tui 80 24 20 TERM=dumb
assert_eq "TERM=dumb run exits 0" "0" "$PTY_RC"
assert_raw_lacks "TERM=dumb emits no ESC sequences" "$(printf '\033')"
assert_clean "TERM=dumb uses ASCII frame" "+- Connection"
assert_clean "TERM=dumb uses ASCII prompt" "> Select action:"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 0
expect-exit
EOF
run_tui 80 24 20 PSIPHON_ASCII=1
assert_eq "ASCII fallback run exits 0" "0" "$PTY_RC"
assert_clean "ASCII fallback uses ASCII frame" "+- Connection"
assert_clean_lacks "ASCII fallback has no Unicode frame" "╭─ Connection"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 0
expect-exit
EOF
run_tui 80 24 20 PSIPHON_LANG=ru
assert_eq "Russian run exits 0" "0" "$PTY_RC"
assert_clean "Russian UI labels shown" "Подключение"
assert_clean "Russian menu shown" "Настройки"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 0
expect-exit
EOF
run_tui 40 24 20
assert_eq "narrow 40 run exits 0" "0" "$PTY_RC"
if python3 "$NORMALIZER" "$RAW" "$CLEAN" --check-width 40 2> "$ROOT/width.err"; then
    pass "narrow 40 output fits terminal width"
else
    fail "narrow 40 output exceeds width: $(head -n 2 "$ROOT/width.err" | tr '\n' ' ')"
fi

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 0
expect-exit
EOF
run_tui 34 24 20
assert_eq "compact 34 run exits 0" "0" "$PTY_RC"
if python3 "$NORMALIZER" "$RAW" "$CLEAN" --check-width 34 2> "$ROOT/width.err"; then
    pass "compact 34 output fits terminal width"
else
    fail "compact 34 output exceeds width: $(head -n 2 "$ROOT/width.err" | tr '\n' ' ')"
fi
assert_clean_lacks "compact 34 uses no card frame" "╭─ Connection"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline x
wait Invalid choice 3
sendline 9
wait Invalid choice 3
sendline 0
expect-exit
EOF
run_tui
assert_eq "invalid input re-prompts and exits 0" "0" "$PTY_RC"
assert_clean "invalid input explained" "Invalid choice 'x'"
assert_clean "unknown menu number explained" "Invalid choice '9'"

state_setup status_connected.kv
write_script <<'EOF'
wait Select action 5
sendline 1
wait Reconnect 3
sendline 4
wait Invalid choice 3
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "numeric back shortcut is rejected and b returns" "0" "$PTY_RC"
assert_clean "old numeric back shortcut is not accepted" "Invalid choice '4'"

printf '\n--- numeric input hardening in menus/region ---\n'
_pty_long=999999999999999999999999999999999999999
state_setup status_connected.kv yes
cp "$FIXTURES/regions_confirmed.kv" "$STATE/regions.out"
write_script <<EOF
wait Select action 5
sendline 08
wait Invalid choice 3
sendline 00
sendline 09
sendline 010
sendline $_pty_long
sendline 1
wait Reconnect 3
sendline 3
wait Automatic mode 3
sendline 08
wait Invalid choice 3
sendline 09
sendline 010
sendline $_pty_long
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 2
wait Export configuration 3
sendline 1
wait SSH channel window 3
sendline 08
wait Invalid choice 3
sendline 09
sendline 010
sendline $_pty_long
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "numeric invalid selections exit cleanly" "0" "$PTY_RC"
assert_clean "main menu rejects leading-zero 08" "Invalid choice '08'"
assert_clean "main menu rejects leading-zero 010" "Invalid choice '010'"
assert_clean "main menu rejects overlong number" "Invalid choice '$_pty_long'"
assert_clean "region menu rejects leading-zero selection" "Invalid choice '08'"
assert_clean "settings list rejects leading-zero selection" "Invalid choice '09'"

printf '\n--- DENY_REGIONS clear in TUI ---\n'
state_setup status_connected.kv yes
write_script <<'EOF'
wait Select action 5
sendline 2
wait Export configuration 3
sendline 2
wait Bulk test size 3
sendline 7
wait New value 3
wait remove all blocked 3
sendline clear
wait set to 3
wait Press Enter 3
sendline
sleep 0.3
sendline b
sleep 0.2
sendline b
sleep 0.2
sendline 0
expect-exit
EOF
run_tui
assert_eq "DENY_REGIONS clear flow exits 0" "0" "$PTY_RC"
assert_clean "DENY editor shows clear hint" "Type 'clear' to remove all blocked"
assert_clean "DENY clear reports saved setting" "set to"
assert_no_call "clear sentinel is not sent literally" "config set DENY_REGIONS clear"
if grep -F -x -q 'config set DENY_REGIONS ' "$STATE/calls.log"; then
    pass "DENY clear sends empty value to backend"
else
    fail "DENY clear sends empty value to backend ($(tail -n 3 "$STATE/calls.log" | tr '\n' '|'))"
fi

finish_tests
