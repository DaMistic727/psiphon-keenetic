#!/bin/sh
# Shared helpers for the Phase 2 functional test suite (POSIX sh / dash).
# shellcheck disable=SC2329  # cleanup/trap handlers are invoked indirectly
# shellcheck disable=SC2034  # globals are consumed by the test files that source this library

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$TESTS_DIR/.." && pwd)
if [ -n "${PSIPHON_TEST_BASE:-}" ]; then
    TEST_BASE=${PSIPHON_TEST_BASE%/}
elif [ -n "${TMPDIR:-}" ]; then
    TEST_BASE=${TMPDIR%/}/psiphon-keenetic-tests
else
    TEST_BASE=/tmp/psiphon-keenetic-tests
fi
[ -n "$TEST_BASE" ] || TEST_BASE=/tmp/psiphon-keenetic-tests
BASE_PATH="$PATH"

mkdir -p "$TEST_BASE" 2>/dev/null || true

resolve_test_shell() {
    if [ -n "${TEST_SHELL:-}" ]; then
        _rts=$(command -v "$TEST_SHELL" 2>/dev/null || true)
        if [ -n "$_rts" ] && [ -x "$_rts" ]; then
            printf '%s\n' "$_rts"
            return 0
        fi
    fi
    _rts_comm=$(ps -o comm= -p "$$" 2>/dev/null | tr -d ' \t\r\n')
    _rts_base=${_rts_comm##*/}
    case "$_rts_base" in
        dash|ash|sh)
            _rts=$(command -v "$_rts_base" 2>/dev/null || true)
            if [ -n "$_rts" ] && [ -x "$_rts" ]; then
                printf '%s\n' "$_rts"
                return 0
            fi
            ;;
    esac
    _rts=$(command -v sh 2>/dev/null || true)
    if [ -n "$_rts" ] && [ -x "$_rts" ]; then
        printf '%s\n' "$_rts"
    else
        printf '%s\n' "/bin/sh"
    fi
}
TEST_SHELL_BIN=$(resolve_test_shell)

TEST_PASS=0
TEST_FAIL=0
ALL_ROOTS=""
ROOT=""
PREFIX=""
TMP=""
RUN_DIR=""
STATE_DIR=""
LOG_DIR=""
SETTINGS=""
TEMPLATE=""
WATCHDOG_BIN=""
WATCHDOGD_BIN=""
CLI_BIN=""
INIT_BIN=""
SUPERVISOR_BIN=""
WD_RC=0

# ---------------------------------------------------------------------------
# Assertions
# ---------------------------------------------------------------------------

pass() {
    TEST_PASS=$((TEST_PASS + 1))
    printf 'ok: %s\n' "$*"
}

fail() {
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'not ok: %s\n' "$*"
}

assert_eq() {
    _ae_desc=$1
    if [ "$2" = "$3" ]; then
        pass "$_ae_desc"
    else
        fail "$_ae_desc (expected [$2], got [$3])"
    fi
}

assert_ne() {
    _an_desc=$1
    if [ "$2" != "$3" ]; then
        pass "$_an_desc"
    else
        fail "$_an_desc (both equal [$2])"
    fi
}

assert_contains() {
    _ac_desc=$1
    if [ -z "$3" ]; then
        fail "$_ac_desc (empty needle)"
        return 0
    fi
    case "$2" in
        *"$3"*) pass "$_ac_desc" ;;
        *) fail "$_ac_desc (missing [$3] in [$2])" ;;
    esac
}

assert_not_contains() {
    _anc_desc=$1
    if [ -z "$3" ]; then
        fail "$_anc_desc (empty needle)"
        return 0
    fi
    case "$2" in
        *"$3"*) fail "$_anc_desc (unexpected [$3] in [$2])" ;;
        *) pass "$_anc_desc" ;;
    esac
}

assert_rc() {
    _ar_desc=$1
    assert_eq "$_ar_desc" "$2" "$3"
}

assert_num_ge() {
    _ang_desc=$1
    if [ "$2" -ge "$3" ] 2>/dev/null; then
        pass "$_ang_desc"
    else
        fail "$_ang_desc (expected [$2] >= [$3])"
    fi
}

assert_num_le() {
    _anl_desc=$1
    if [ "$2" -le "$3" ] 2>/dev/null; then
        pass "$_anl_desc"
    else
        fail "$_anl_desc (expected [$2] <= [$3])"
    fi
}

assert_file_exists() {
    _afe_desc=$1
    if [ -e "$2" ]; then
        pass "$_afe_desc"
    else
        fail "$_afe_desc (missing $2)"
    fi
}

assert_file_absent() {
    _afa_desc=$1
    if [ ! -e "$2" ] && [ ! -L "$2" ]; then
        pass "$_afa_desc"
    else
        fail "$_afa_desc (unexpected $2)"
    fi
}

assert_file_contains() {
    _afc_desc=$1
    if [ -r "$2" ] && grep -F -e "$3" "$2" >/dev/null 2>&1; then
        pass "$_afc_desc"
    else
        fail "$_afc_desc (missing [$3] in ${2})"
    fi
}

assert_file_not_contains() {
    _afn_desc=$1
    if [ -r "$2" ] && grep -F -e "$3" "$2" >/dev/null 2>&1; then
        fail "$_afn_desc (unexpected [$3] in ${2})"
    else
        pass "$_afn_desc"
    fi
}

assert_files_equal() {
    _afq_desc=$1
    if [ -f "$2" ] && [ -f "$3" ] && cmp -s "$2" "$3"; then
        pass "$_afq_desc"
    else
        fail "$_afq_desc (files differ: $2 vs $3)"
    fi
}

assert_file_size() {
    _afs_desc=$1
    if [ ! -f "$2" ]; then
        fail "$_afs_desc (missing $2)"
        return 0
    fi
    _afs_actual=$(wc -c < "$2" 2>/dev/null | tr -d ' \t\r\n')
    assert_eq "$_afs_desc" "$3" "$_afs_actual"
}

assert_file_mode() {
    _afm_desc=$1
    if [ ! -e "$2" ]; then
        fail "$_afm_desc (missing $2)"
        return 0
    fi
    # shellcheck disable=SC2012  # portable mode display on macOS/Linux
    _afm_actual=$(ls -ld "$2" 2>/dev/null | awk '{print substr($1, 1, 10)}')
    assert_eq "$_afm_desc" "$3" "$_afm_actual"
}

# ---------------------------------------------------------------------------
# Process and file utilities
# ---------------------------------------------------------------------------

test_pid_alive() {
    _tpa_pid=$1
    case "$_tpa_pid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    kill -0 "$_tpa_pid" 2>/dev/null || return 1
    if [ -r "/proc/$_tpa_pid/stat" ]; then
        _tpa_state=$(sed 's/^.*) //' "/proc/$_tpa_pid/stat" 2>/dev/null | cut -d' ' -f1)
        [ -n "$_tpa_state" ] || return 1
        [ "$_tpa_state" != "Z" ] || return 1
    else
        _tpa_state=$(ps -o stat= -p "$_tpa_pid" 2>/dev/null | tr -d ' ')
        [ -n "$_tpa_state" ] || return 1
        case "$_tpa_state" in
            Z*) return 1 ;;
        esac
    fi
    return 0
}

track_pid() {
    _tt_pid=$1
    case "$_tt_pid" in
        ''|*[!0-9]*) return 0 ;;
    esac
    printf '%s\n' "$_tt_pid" >> "$ROOT/pids.tracked"
}

stop_root_processes() {
    _srp_root=$1
    _srp_pass=0
    while [ "$_srp_pass" -lt 2 ]; do
        for _srp_file in \
            "$_srp_root/pids.tracked" \
            "$_srp_root/tmp/psiphon/run/supervisor.pid" \
            "$_srp_root/tmp/psiphon/run/client.pid" \
            "$_srp_root/tmp/psiphon/run/watchdogd.pid" \
            "$_srp_root/tmp/psiphon/run/watchdog.lock/pid" \
            "$_srp_root/mocksup/pids.log"; do
            [ -r "$_srp_file" ] || continue
            while IFS= read -r _srp_pid || [ -n "$_srp_pid" ]; do
                case "$_srp_pid" in
                    ''|*[!0-9]*) continue ;;
                esac
                if [ "$_srp_pass" -eq 0 ]; then
                    kill -TERM "$_srp_pid" 2>/dev/null || true
                else
                    kill -KILL "$_srp_pid" 2>/dev/null || true
                fi
            done < "$_srp_file"
        done
        if [ "$_srp_pass" -eq 0 ]; then
            sleep 0.2
        fi
        _srp_pass=$((_srp_pass + 1))
    done
}

cleanup_all() {
    trap '' 1 2 15
    _ca_roots=$ALL_ROOTS
    ALL_ROOTS=""
    for _ca_root in $_ca_roots; do
        stop_root_processes "$_ca_root"
        rm -rf "$_ca_root"
    done
    return 0
}

finish_tests() {
    printf 'SUMMARY %s: pass=%s fail=%s\n' "$(basename "$0")" "$TEST_PASS" "$TEST_FAIL"
    if [ "$TEST_FAIL" -gt 0 ]; then
        exit 1
    fi
    exit 0
}

wait_for_file() {
    _wff_file=$1
    _wff_max=${2:-100}
    _wff_i=0
    while [ "$_wff_i" -lt "$_wff_max" ]; do
        if [ -e "$_wff_file" ]; then
            return 0
        fi
        sleep 0.1
        _wff_i=$((_wff_i + 1))
    done
    return 1
}

wait_for_pattern() {
    _wfp_file=$1
    _wfp_pat=$2
    _wfp_max=${3:-100}
    _wfp_i=0
    while [ "$_wfp_i" -lt "$_wfp_max" ]; do
        if [ -r "$_wfp_file" ] && grep -F -e "$_wfp_pat" "$_wfp_file" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
        _wfp_i=$((_wfp_i + 1))
    done
    return 1
}

wait_pid_gone() {
    _wpg_pid=$1
    _wpg_max=${2:-100}
    _wpg_i=0
    while [ "$_wpg_i" -lt "$_wpg_max" ]; do
        if ! test_pid_alive "$_wpg_pid"; then
            return 0
        fi
        sleep 0.1
        _wpg_i=$((_wpg_i + 1))
    done
    return 1
}

kv_get() {
    _kg_file=$1
    _kg_key=$2
    [ -r "$_kg_file" ] || return 0
    awk -v k="$_kg_key" \
        'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' \
        "$_kg_file"
}

kv_set() {
    _ks_file=$1
    _ks_key=$2
    _ks_val=$3
    _ks_dir=${_ks_file%/*}
    if [ "$_ks_dir" = "$_ks_file" ]; then
        _ks_dir=.
    fi
    mkdir -p "$_ks_dir" 2>/dev/null || true
    if [ -r "$_ks_file" ]; then
        _ks_tmp="$_ks_file.tmp.$$"
        if ! awk -v k="$_ks_key" -v v="$_ks_val" '
            BEGIN { done = 0 }
            index($0, k "=") == 1 {
                if (!done) {
                    print k "=" v
                    done = 1
                }
                next
            }
            { print }
            END {
                if (!done) {
                    print k "=" v
                }
            }
        ' "$_ks_file" > "$_ks_tmp"; then
            rm -f "$_ks_tmp"
            return 1
        fi
        mv -f "$_ks_tmp" "$_ks_file"
    else
        printf '%s=%s\n' "$_ks_key" "$_ks_val" > "$_ks_file"
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Temp root setup (all production files are copied into the root)
# ---------------------------------------------------------------------------

install_script() {
    _is_src=$1
    _is_dst=$2
    _is_tmp="${_is_dst}.tmp.$$"
    mkdir -p "${_is_dst%/*}"
    if ! sed "1s|^#!.*|#!$TEST_SHELL_BIN|" "$_is_src" > "$_is_tmp"; then
        rm -f "$_is_tmp"
        return 1
    fi
    mv -f "$_is_tmp" "$_is_dst"
    chmod 755 "$_is_dst"
}

install_production_files() {
    mkdir -p "$PREFIX/bin" "$PREFIX/sbin" "$PREFIX/etc/init.d" "$PREFIX/etc/psiphon" \
        "$PREFIX/var/lib/psiphon/data"
    mkdir -p "$ROOT/lib"
    cp "$REPO_DIR"/lib/*.sh "$ROOT/lib/" 2>/dev/null || true
    install_script "$REPO_DIR/bin/psiphon" "$PREFIX/bin/psiphon"
    install_script "$REPO_DIR/etc/init.d/S99psiphon" "$PREFIX/etc/init.d/S99psiphon"
    install_script "$REPO_DIR/sbin/psiphon-run" "$PREFIX/sbin/psiphon-run"
    install_script "$REPO_DIR/sbin/psiphon-supervisor" "$PREFIX/sbin/psiphon-supervisor"
    install_script "$REPO_DIR/sbin/psiphon-watchdog" "$PREFIX/sbin/psiphon-watchdog"
    install_script "$REPO_DIR/sbin/psiphon-watchdogd" "$PREFIX/sbin/psiphon-watchdogd"
    for _ipf_chk in psiphon-check-youtube psiphon-check-gemini psiphon-check-custom psiphon-ndm; do
        if [ -f "$REPO_DIR/sbin/$_ipf_chk" ]; then
            install_script "$REPO_DIR/sbin/$_ipf_chk" "$PREFIX/sbin/$_ipf_chk"
        fi
    done
    cp "$REPO_DIR/etc/psiphon/settings.conf" "$SETTINGS"
    cp "$REPO_DIR/etc/psiphon/psiphon.config.in" "$TEMPLATE"
}

install_mock_curl() {
    mkdir -p "$ROOT/mockcurl"
    install_script "$TESTS_DIR/mock-curl.sh" "$ROOT/mockcurl/curl"
}

install_fake_client() {
    install_script "$TESTS_DIR/fake-client.sh" "$PREFIX/sbin/psiphon-tunnel-core"
}

install_mock_supervisor() {
    install_script "$TESTS_DIR/mock-supervisor.sh" "$PREFIX/sbin/psiphon-supervisor"
}

install_mock_core() {
    install_script "$TESTS_DIR/mock-core.sh" "$PREFIX/sbin/psiphon-watchdog"
}

export_test_env() {
    export PSIPHON_ROOT="$ROOT"
    export PSIPHON_LIB_DIR="$ROOT/lib"
    export PSIPHON_NET_TCP_FILE="$ROOT/net_tcp"
    export PSIPHON_NET_TCP6_FILE="$ROOT/net_tcp6"
    export PATH="$ROOT/mockcurl:$BASE_PATH"
    export MOCK_CURL_DIR="$ROOT/mockcurl"
    export MOCK_SUP_DIR="$ROOT/mocksup"
    export MOCK_CORE_DIR="$ROOT/mockcore"
    export MOCK_CLIENT_BIN="$PREFIX/sbin/psiphon-tunnel-core"
}

set_paths() {
    PREFIX="$ROOT/opt"
    TMP="$ROOT/tmp/psiphon"
    RUN_DIR="$TMP/run"
    STATE_DIR="$TMP/state"
    LOG_DIR="$TMP/log"
    SETTINGS="$PREFIX/etc/psiphon/settings.conf"
    TEMPLATE="$PREFIX/etc/psiphon/psiphon.config.in"
    WATCHDOG_BIN="$PREFIX/sbin/psiphon-watchdog"
    WATCHDOGD_BIN="$PREFIX/sbin/psiphon-watchdogd"
    CLI_BIN="$PREFIX/bin/psiphon"
    INIT_BIN="$PREFIX/etc/init.d/S99psiphon"
    SUPERVISOR_BIN="$PREFIX/sbin/psiphon-supervisor"
    STATE_FILE="$STATE_DIR/watchdog.state"
    DAEMON_STATE="$STATE_DIR/watchdogd.state"
}

create_root() {
    ROOT=$(mktemp -d "$TEST_BASE/p2t.XXXXXX") || {
        echo "cannot create temp root under $TEST_BASE" >&2
        exit 1
    }
    ALL_ROOTS="$ALL_ROOTS $ROOT"
    set_paths
    install_production_files
    install_mock_curl
    mkdir -p "$ROOT/mocksup" "$ROOT/mockcore"
    export_test_env
}

reset_runtime() {
    if [ -z "$ROOT" ]; then
        create_root
    fi
    case "$ROOT" in
        "$TEST_BASE"/p2t.*) ;;
        *)
            echo "refusing to reset unexpected ROOT: [$ROOT]" >&2
            exit 1
            ;;
    esac
    stop_root_processes "$ROOT"
    rm -rf "$ROOT/tmp" "$ROOT/mocksup" "$ROOT/mockcore" "$ROOT/mockcurl"
    rm -f "$ROOT/net_tcp" "$ROOT/net_tcp6" "$ROOT/pids.tracked" "$ROOT/out" "$ROOT/err" "$ROOT/rc"
    mkdir -p "$RUN_DIR" "$STATE_DIR" "$LOG_DIR" "$ROOT/mocksup" "$ROOT/mockcore" "$ROOT/mockcurl"
    install_production_files
    install_mock_curl
    export_test_env
}

settings_set() {
    kv_set "$SETTINGS" "$1" "$2"
}

apply_fast_settings() {
    settings_set CHECK_INTERVAL_SEC 5
    settings_set RETRY_INTERVAL_SEC 3
    settings_set STARTUP_GRACE_SEC 1
    settings_set ROTATE_TIMEOUT_SEC 3
    settings_set TUNNEL_READY_TIMEOUT_SEC 3
    settings_set POST_ROTATE_POLL_SEC 1
    settings_set MAX_ROTATIONS_PER_HOUR 6
    settings_set LOG_MAX_KB 256
    settings_set LOG_KEEP_KB 128
}

# ---------------------------------------------------------------------------
# Mock curl control
# ---------------------------------------------------------------------------

curl_conf_reset() {
    mkdir -p "$MOCK_CURL_DIR"
    cat > "$MOCK_CURL_DIR/conf" <<'EOF'
wan_cf_rc=0
wan_cf_code=200
wan_gh_rc=0
wan_gh_code=200
live_rc=0
live_code=204
live_fail_times=0
live_fail_rc=7
live_fail_code=000
trace_rc=0
trace_ip=198.51.100.10
trace_loc=US
trace_body_file=
google_rc=0
google_gl=US
google_body_file=
speed_rc=0
speed_http=200
speed_size=1048576
speed_start=0.1
speed_total=1.1
delay_url_match=
delay_proxied=0
delay_sec=1
EOF
    rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CURL_DIR/live.count" \
        "$MOCK_CURL_DIR/delay.marker" "$MOCK_CURL_DIR/seq" \
        "$MOCK_CURL_DIR/speed.seen"
}

curl_conf_set() {
    printf '%s\n' "$1" >> "$MOCK_CURL_DIR/conf"
}

after_rotate_from_current() {
    mkdir -p "$MOCK_SUP_DIR"
    cp "$MOCK_CURL_DIR/conf" "$MOCK_SUP_DIR/after_rotate.conf"
    for _arf_kv in "$@"; do
        printf '%s\n' "$_arf_kv" >> "$MOCK_SUP_DIR/after_rotate.conf"
    done
}

after_rotate_clear() {
    rm -f "$MOCK_SUP_DIR/after_rotate.conf"
}

count_calls() {
    if [ -r "$MOCK_CURL_DIR/calls.log" ]; then
        grep -F -c -e "$1" "$MOCK_CURL_DIR/calls.log" 2>/dev/null || true
    else
        printf '0\n'
    fi
}

count_in_file() {
    if [ -r "$1" ]; then
        grep -F -c -e "$2" "$1" 2>/dev/null || true
    else
        printf '0\n'
    fi
}

# ---------------------------------------------------------------------------
# Network listener fixture (NET_TCP_FILE)
# ---------------------------------------------------------------------------

seed_net_tcp() {
    _snt_profile=${1:-loopback}
    _snt_hex=$(printf '%04X' 10810)
    _snt_hdr='  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
    case "$_snt_profile" in
        unknown)
            rm -f "$ROOT/net_tcp" "$ROOT/net_tcp6"
            return 0
            ;;
        loopback)
            _snt_line="   0: 0100007F:${_snt_hex} 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0 100 0 0 10 0"
            ;;
        wildcard)
            _snt_line="   0: 00000000:${_snt_hex} 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0 100 0 0 10 0"
            ;;
        other)
            _snt_line="   0: 0A000001:${_snt_hex} 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0 100 0 0 10 0"
            ;;
        no)
            _snt_line=""
            ;;
        *)
            _snt_line="   0: 0100007F:${_snt_hex} 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0 100 0 0 10 0"
            ;;
    esac
    {
        printf '%s\n' "$_snt_hdr"
        if [ -n "$_snt_line" ]; then
            printf '%s\n' "$_snt_line"
        fi
    } > "$ROOT/net_tcp"
}

# ---------------------------------------------------------------------------
# State fixtures
# ---------------------------------------------------------------------------

seed_core_state() {
    mkdir -p "$STATE_DIR"
    cat > "$STATE_FILE" <<'EOF'
state=OK
last_result=ok
last_reason=ok
last_check=1000000001
last_success=1000000000
last_exit_ip=203.0.113.1
last_country=DE
last_google_country=CH
last_google_check=1000000002
slow_fail_count=0
generation=1
rotation_performed=0
rotation_suppressed=0
last_rotation_at=0
last_wan_ok=1000000004
updated=1000000005
EOF
    for _scs_kv in "$@"; do
        kv_set "$STATE_FILE" "${_scs_kv%%=*}" "${_scs_kv#*=}"
    done
}

seed_daemon_state() {
    mkdir -p "$STATE_DIR"
    cat > "$DAEMON_STATE" <<'EOF'
backoff_stage=0
backoff_until=0
hour_start=0
hour_rotations=0
next_run=0
last_delay_sec=0
last_core_exit=0
last_rotation_performed=0
updated=0
EOF
    for _sds_kv in "$@"; do
        kv_set "$DAEMON_STATE" "${_sds_kv%%=*}" "${_sds_kv#*=}"
    done
}

# ---------------------------------------------------------------------------
# Mock supervisor/client stack for watchdog tests
# ---------------------------------------------------------------------------

replace_mock_client() {
    _rmc_newgen=$1
    _rmc_old=""
    if [ -r "$RUN_DIR/client.pid" ]; then
        IFS= read -r _rmc_old < "$RUN_DIR/client.pid" || true
    fi
    case "$_rmc_old" in
        ''|*[!0-9]*) ;;
        *) kill -TERM "$_rmc_old" 2>/dev/null || true ;;
    esac
    "$PREFIX/sbin/psiphon-tunnel-core" -config mock </dev/null >/dev/null 2>&1 &
    _rmc_newpid=$!
    track_pid "$_rmc_newpid"
    printf '%s\n' "$_rmc_newpid" > "$RUN_DIR/client.pid"
    _rmc_tmp="$RUN_DIR/generation.tmp.$$"
    printf '%s\n' "$_rmc_newgen" > "$_rmc_tmp"
    mv -f "$_rmc_tmp" "$RUN_DIR/generation"
    REPLACED_CLIENT_PID=$_rmc_newpid
}

start_mock_stack() {
    mkdir -p "$RUN_DIR" "$STATE_DIR" "$LOG_DIR" "$MOCK_SUP_DIR"
    printf '1\n' > "$RUN_DIR/generation"
    "$PREFIX/sbin/psiphon-tunnel-core" -config mock </dev/null \
        >> "$LOG_DIR/client.log" 2>&1 &
    _sms_client=$!
    track_pid "$_sms_client"
    printf '%s\n' "$_sms_client" > "$RUN_DIR/client.pid"
    "$PREFIX/sbin/psiphon-supervisor" </dev/null \
        >> "$LOG_DIR/supervisor.log" 2>&1 &
    _sms_sup=$!
    track_pid "$_sms_sup"
    wait_for_file "$RUN_DIR/supervisor.pid" 50 || true
    wait_for_file "$RUN_DIR/supervisor.state" 50 || true
}

setup_watchdog_case() {
    reset_runtime
    apply_fast_settings
    install_fake_client
    install_mock_supervisor
    seed_net_tcp loopback
    curl_conf_reset
    after_rotate_clear
    start_mock_stack
}

run_watchdog() {
    "$WATCHDOG_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

# Install the trap after all helper definitions are loaded.
trap cleanup_all 0
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
