#!/bin/sh
# shellcheck disable=SC2034  # TUI_*/TS_* globals form the internal UI state
# shellcheck disable=SC2329  # trap handlers are invoked indirectly
# Interactive line-oriented TUI for psiphon-keenetic.
#
# The TUI never parses settings/state files and never writes configuration:
# all data and actions go through the backend command (default: self).
# Reads "status --kv" with a strict whitelist parser (no eval/source).
# Does not poll: it blocks on /dev/tty input and refreshes only on screen
# transitions, user actions or the explicit "r" shortcut.

TUI_CR=$(printf '\r')
TUI_TAB=$(printf '\t')
TUI_BS=$(printf '\134')
TUI_BACKEND=""
TUI_TMP=""
TUI_TTY_OPEN=0
TUI_CLEANUP_DONE=0
TUI_SIGNAL=0
TUI_ACTION_PID=""
TUI_READER_PID=""
TUI_RUNNING=0
TUI_ERROR=""
TUI_READ_STATUS=ok
TUI_INPUT=""
TUI_LATEST_STATE=unchecked
TUI_LATEST_INSTALLED=""
TUI_LATEST_VERSION=""
TUI_LATEST_ERROR=""
TUI_LOAD_ERR=""

TUI_R_CONFIRMED=0
TUI_R_GENERATION=""
TUI_R_STALE=1
TUI_R_REGIONS=""
TUI_R_VALID=0
TUI_R_REASON=not_reported

TS_STATE=UNKNOWN
TS_SERVICE_RUNNING=0
TS_SERVICE_STATE=""
TS_SERVICE_PID=""
TS_SERVICE_BACKOFF=""
TS_CLIENT_RUNNING=0
TS_CLIENT_UPTIME=""
TS_TUNNEL_VERIFIED=0
TS_TUNNEL_FRESH=0
TS_TUNNEL_STALE=1
TS_EXIT_IP=""
TS_COUNTRY=""
TS_GENERATION=""
TS_TUNNEL_AGE=""
TS_TUNNEL_LAST_RESULT=""
TS_TUNNEL_LAST_REASON=""
TS_TUNNEL_ERROR_CLASS=""
TS_LAST_ERROR=""
TS_LISTENER_PORT=""
TS_LISTENER_STATE=""
TS_WATCHDOG_ENABLED=""
TS_WATCHDOG_MODE=""
TS_WATCHDOG_DAEMON_RUNNING=0
TS_REGION_REQUESTED=""
TS_VERSION_PROJECT=""
TS_VERSION_INSTALLED=""
TS_VERSION_PREVIOUS=""
TS_ROLLBACK_AVAILABLE=0
TS_RSS_KB=""
TS_AUTOSTART_ENABLED=1
TS_HTTP_ENABLED=0
TS_CONFIG_VALID=1

# ---------------------------------------------------------------------------
# Basic utilities (POSIX sh, no local/eval)
# ---------------------------------------------------------------------------

tui_is_uint() {
    case "${1:-}" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "${#1}" -le 9 ] || return 1
    case "$1" in
        0) return 0 ;;
        0*) return 1 ;;
    esac
    return 0
}

tui_is_cc() {
    case "${1:-}" in [A-Z][A-Z]) return 0 ;; *) return 1 ;; esac
}

tui_trim_input() {
    _tti=${TUI_INPUT:-}
    while :; do
        case "$_tti" in
            ' '*|"$TUI_TAB"*) _tti=${_tti#?} ;;
            *) break ;;
        esac
    done
    while :; do
        case "$_tti" in
            *' '|*"$TUI_TAB") _tti=${_tti%?} ;;
            *) break ;;
        esac
    done
    TUI_INPUT=$_tti
}

tui_input_safe() {
    case "${1:-}" in
        *[[:cntrl:]]*) return 1 ;;
    esac
    if [ "${#1}" -gt 512 ] 2>/dev/null; then
        return 1
    fi
    return 0
}

tui_version_label() {
    _tvl_in=${1:-}
    if [ -z "$_tvl_in" ]; then
        TUI_VERSION_TEXT="unknown"
        return 0
    fi
    case "$_tvl_in" in
        v*) TUI_VERSION_TEXT=$_tvl_in ;;
        *) TUI_VERSION_TEXT="v$_tvl_in" ;;
    esac
}

tui_country_label() {
    _tcl_code=${1:-}
    if ! tui_is_cc "$_tcl_code"; then
        TUI_COUNTRY_TEXT=$_tcl_code
        return 0
    fi
    ui_country_name "$_tcl_code"
    TUI_COUNTRY_TEXT="$_tcl_code $UI_G_DOT $UI_COUNTRY_NAME"
}

tui_first_line() {
    _tfl_file=${1:-}
    TUI_FIRST_LINE=""
    [ -r "$_tfl_file" ] || return 0
    while IFS= read -r _tfl_line || [ -n "$_tfl_line" ]; do
        _tfl_line=${_tfl_line%"$TUI_CR"}
        case "$_tfl_line" in
            '') continue ;;
            *) TUI_FIRST_LINE=$(ui_sanitize "$_tfl_line"); return 0 ;;
        esac
    done < "$_tfl_file"
    return 0
}

tui_backend_capture() {
    _tbc_out=$1
    _tbc_err=$2
    shift 2
    if [ "$TUI_SIGNAL" != 0 ]; then
        return "$TUI_SIGNAL"
    fi
    : > "$_tbc_out" 2>/dev/null || return 1
    : > "$_tbc_err" 2>/dev/null || return 1
    "$TUI_BACKEND" "$@" < /dev/null > "$_tbc_out" 2> "$_tbc_err" &
    TUI_ACTION_PID=$!
    if [ "$TUI_SIGNAL" != 0 ]; then
        kill -TERM "$TUI_ACTION_PID" 2>/dev/null || true
        wait "$TUI_ACTION_PID" 2>/dev/null || true
        TUI_ACTION_PID=""
        return "$TUI_SIGNAL"
    fi
    _tbc_rc=0
    while :; do
        wait "$TUI_ACTION_PID"
        _tbc_rc=$?
        if kill -0 "$TUI_ACTION_PID" 2>/dev/null; then
            if [ "$TUI_SIGNAL" != 0 ]; then
                kill -TERM "$TUI_ACTION_PID" 2>/dev/null || true
                wait "$TUI_ACTION_PID" 2>/dev/null || true
                _tbc_rc=$TUI_SIGNAL
                break
            fi
            continue
        fi
        break
    done
    TUI_ACTION_PID=""
    return "$_tbc_rc"
}

tui_run_stream() {
    if [ "$TUI_SIGNAL" != 0 ]; then
        ui_restore_terminal
        return "$TUI_SIGNAL"
    fi
    ui_restore_terminal
    "$@" < /dev/null &
    TUI_ACTION_PID=$!
    if [ "$TUI_SIGNAL" != 0 ]; then
        kill -TERM "$TUI_ACTION_PID" 2>/dev/null || true
        wait "$TUI_ACTION_PID" 2>/dev/null || true
        TUI_ACTION_PID=""
        return "$TUI_SIGNAL"
    fi
    _trs_rc=0
    while :; do
        wait "$TUI_ACTION_PID"
        _trs_rc=$?
        if kill -0 "$TUI_ACTION_PID" 2>/dev/null; then
            if [ "$TUI_SIGNAL" != 0 ]; then
                kill -TERM "$TUI_ACTION_PID" 2>/dev/null || true
                wait "$TUI_ACTION_PID" 2>/dev/null || true
                _trs_rc=$TUI_SIGNAL
                break
            fi
            continue
        fi
        break
    done
    TUI_ACTION_PID=""
    if [ "$TUI_SIGNAL" != 0 ] && [ "$_trs_rc" = 0 ]; then
        _trs_rc=$TUI_SIGNAL
    fi
    return "$_trs_rc"
}

tui_signal() {
    TUI_SIGNAL=$1
    if [ -n "${TUI_ACTION_PID:-}" ]; then
        kill -TERM "$TUI_ACTION_PID" 2>/dev/null || true
    fi
    if [ -n "${TUI_READER_PID:-}" ]; then
        kill -TERM "$TUI_READER_PID" 2>/dev/null || true
    fi
}

tui_cleanup() {
    if [ "${TUI_CLEANUP_DONE:-0}" = 1 ]; then
        return 0
    fi
    TUI_CLEANUP_DONE=1
    trap '' HUP INT TERM
    if [ -n "${TUI_ACTION_PID:-}" ]; then
        kill -TERM "$TUI_ACTION_PID" 2>/dev/null || true
        wait "$TUI_ACTION_PID" 2>/dev/null || true
        TUI_ACTION_PID=""
    fi
    if [ -n "${TUI_READER_PID:-}" ]; then
        kill -TERM "$TUI_READER_PID" 2>/dev/null || true
        wait "$TUI_READER_PID" 2>/dev/null || true
        TUI_READER_PID=""
    fi
    ui_restore_terminal
    if [ "${TUI_TTY_OPEN:-0}" = 1 ]; then
        exec 3<&- 2>/dev/null || true
        exec 4>&- 2>/dev/null || true
        TUI_TTY_OPEN=0
    fi
    if [ -n "${TUI_TMP:-}" ] && [ -d "$TUI_TMP" ]; then
        rm -rf "$TUI_TMP" 2>/dev/null || true
    fi
    return 0
}

tui_exit_now() {
    _ten_code=${1:-0}
    tui_cleanup
    exit "$_ten_code"
}

tui_read_line() {
    TUI_INPUT=""
    TUI_ERROR=""
    if [ "$TUI_SIGNAL" != 0 ]; then
        TUI_READ_STATUS=signal
        return 0
    fi
    : > "$TUI_TMP/input" 2>/dev/null || true
    (
        IFS= read -r _trl_line <&3
        _trl_rc=$?
        if [ "$_trl_rc" -eq 0 ]; then
            _trl_line=${_trl_line%"$TUI_CR"}
            printf '%s' "$_trl_line" > "$TUI_TMP/input"
            exit 0
        fi
        : > "$TUI_TMP/input"
        exit 1
    ) &
    TUI_READER_PID=$!
    if [ "$TUI_SIGNAL" != 0 ]; then
        kill -TERM "$TUI_READER_PID" 2>/dev/null || true
        wait "$TUI_READER_PID" 2>/dev/null || true
        TUI_READER_PID=""
        TUI_READ_STATUS=signal
        return 0
    fi
    _trl_wait_rc=1
    while :; do
        wait "$TUI_READER_PID"
        _trl_wait_rc=$?
        if kill -0 "$TUI_READER_PID" 2>/dev/null; then
            if [ "$TUI_SIGNAL" != 0 ]; then
                kill -TERM "$TUI_READER_PID" 2>/dev/null || true
                wait "$TUI_READER_PID" 2>/dev/null || true
                break
            fi
            continue
        fi
        break
    done
    TUI_READER_PID=""
    if [ "$TUI_SIGNAL" != 0 ]; then
        TUI_READ_STATUS=signal
        return 0
    fi
    if [ "$_trl_wait_rc" -eq 0 ]; then
        TUI_INPUT=""
        IFS= read -r TUI_INPUT < "$TUI_TMP/input" || true
        TUI_INPUT=${TUI_INPUT%"$TUI_CR"}
        TUI_READ_STATUS=ok
    else
        TUI_READ_STATUS=eof
    fi
    return 0
}

tui_prompt_only() {
    _tpo_key=$1
    if [ -n "${TUI_ERROR:-}" ]; then
        printf '\n'
        ui_message_warn "$TUI_ERROR"
    fi
    ui_t "$_tpo_key"
    _tpo_msg=$UI_MSG
    ui_prompt_line "$_tpo_msg"
}

tui_title_line() {
    _ttl_key=$1
    ui_t "$_ttl_key"
    if [ "$UI_COLOR" = 1 ]; then
        printf ' %s%s%s\n' "$UI_C_TITLE" "$UI_MSG" "$UI_C_RESET"
    else
        printf ' %s\n' "$UI_MSG"
    fi
}

tui_pause_enter() {
    printf '\n'
    ui_t prompt_press_enter_return
    ui_prompt_line "$UI_MSG"
    tui_read_line
    case "$TUI_READ_STATUS" in
        signal) tui_exit_now "$TUI_SIGNAL" ;;
        eof) return 0 ;;
    esac
    return 0
}

tui_exit_after_reload_prompt() {
    printf '\n'
    ui_t prompt_press_enter_exit
    ui_prompt_line "$UI_MSG"
    tui_read_line
    case "$TUI_READ_STATUS" in
        signal) tui_exit_now "$TUI_SIGNAL" ;;
    esac
    tui_exit_now 0
}

tui_invalid_choice() {
    _tic_in=$(ui_sanitize "${1:-}")
    ui_t msg_invalid_choice_prefix; _tic_a=$UI_MSG
    ui_t msg_invalid_choice_hint; _tic_b=$UI_MSG
    TUI_ERROR="$_tic_a '$_tic_in'. $_tic_b"
}

tui_show_error_panel() {
    _tsep_reason=$(ui_sanitize "${1:-}")
    _tsep_action=$(ui_sanitize "${2:-}")
    ui_t title_operation_failed; _tsep_title=$UI_MSG
    ui_card_begin "$_tsep_title"
    ui_t reason; ui_card_wrap "$UI_MSG" "$_tsep_reason"
    ui_t action; ui_card_wrap "$UI_MSG" "$_tsep_action"
    ui_card_end
    tui_pause_enter
}

# Writes a status/error message from a backend capture, restoring the terminal.
tui_show_backend_failure() {
    _tsbf_errfile=${1:-}
    _tsbf_action_key=${2:-backend_failed_action}
    tui_first_line "$_tsbf_errfile"
    _tsbf_reason=$TUI_FIRST_LINE
    if [ -z "$_tsbf_reason" ]; then
        ui_t msg_backend_error
        _tsbf_reason=$UI_MSG
    fi
    ui_t "$_tsbf_action_key"
    _tsbf_action=$UI_MSG
    ui_restore_terminal
    printf '\n'
    tui_show_error_panel "$_tsbf_reason" "$_tsbf_action"
}

# ---------------------------------------------------------------------------
# Backend state (status --kv)
# ---------------------------------------------------------------------------

tui_kv_unescape() {
    _tku_in=${1:-}
    _tku_out=""
    while [ -n "$_tku_in" ]; do
        _tku_c=${_tku_in%"${_tku_in#?}"}
        _tku_in=${_tku_in#?}
        if [ "$_tku_c" = "$TUI_BS" ] && [ -n "$_tku_in" ]; then
            _tku_n=${_tku_in%"${_tku_in#?}"}
            _tku_in=${_tku_in#?}
            case "$_tku_n" in
                n) _tku_out="${_tku_out} " ;;
                r) : ;;
                t) _tku_out="${_tku_out} " ;;
                "$TUI_BS") _tku_out="${_tku_out}${TUI_BS}" ;;
                *) _tku_out="${_tku_out}${TUI_BS}${_tku_n}" ;;
            esac
        else
            _tku_out="${_tku_out}${_tku_c}"
        fi
    done
    TUI_VALUE=$_tku_out
}

tui_kv_assign() {
    _tka_key=$1
    _tka_val=$2
    case "$_tka_key" in
        instance) TS_INSTANCE=$_tka_val ;;
        state) TS_STATE=$_tka_val ;;
        service.running) TS_SERVICE_RUNNING=$_tka_val ;;
        service.state) TS_SERVICE_STATE=$_tka_val ;;
        service.pid) TS_SERVICE_PID=$_tka_val ;;
        service.backoff_sec) TS_SERVICE_BACKOFF=$_tka_val ;;
        service.uptime_sec) : ;;
        client.running) TS_CLIENT_RUNNING=$_tka_val ;;
        client.uptime_sec) TS_CLIENT_UPTIME=$_tka_val ;;
        client.generation) : ;;
        client.active_tunnels) TS_ACTIVE_TUNNELS=$_tka_val ;;
        tunnel.verified) TS_TUNNEL_VERIFIED=$_tka_val ;;
        tunnel.fresh) TS_TUNNEL_FRESH=$_tka_val ;;
        tunnel.stale) TS_TUNNEL_STALE=$_tka_val ;;
        tunnel.exit_ip) TS_EXIT_IP=$_tka_val ;;
        tunnel.country) TS_COUNTRY=$_tka_val ;;
        tunnel.server_region) TS_SERVER_REGION=$_tka_val ;;
        tunnel.pool_size) TS_TUNNEL_POOL_SIZE=$_tka_val ;;
        tunnel.pool_degraded) TS_TUNNEL_POOL_DEGRADED=$_tka_val ;;
        tunnel.pool_unique_ips) TS_TUNNEL_POOL_UNIQUE_IPS=$_tka_val ;;
        tunnel.generation) TS_GENERATION=$_tka_val ;;
        tunnel.age_sec) TS_TUNNEL_AGE=$_tka_val ;;
        tunnel.last_result) TS_TUNNEL_LAST_RESULT=$_tka_val ;;
        tunnel.last_reason) TS_TUNNEL_LAST_REASON=$_tka_val ;;
        tunnel.error_class) TS_TUNNEL_ERROR_CLASS=$_tka_val ;;
        last_error) TS_LAST_ERROR=$_tka_val ;;
        listener.port) TS_LISTENER_PORT=$_tka_val ;;
        listener.state) TS_LISTENER_STATE=$_tka_val ;;
        watchdog.enabled) TS_WATCHDOG_ENABLED=$_tka_val ;;
        watchdog.mode) TS_WATCHDOG_MODE=$_tka_val ;;
        watchdog.daemon_running) TS_WATCHDOG_DAEMON_RUNNING=$_tka_val ;;
        watchdog.turbo_mode) TS_WATCHDOG_TURBO=$_tka_val ;;
        watchdog.checks_enabled) TS_CHECKS_ENABLED=$_tka_val ;;
        region.requested) TS_REGION_REQUESTED=$_tka_val ;;
        region.pool) TS_REGION_POOL=$_tka_val ;;
        region.active) TS_REGION_ACTIVE=$_tka_val ;;
        region.last_good) TS_REGION_LAST_GOOD=$_tka_val ;;
        services.youtube) TS_SVC_YOUTUBE=$_tka_val ;;
        services.gemini) TS_SVC_GEMINI=$_tka_val ;;
        services.aistudio) TS_SVC_AISTUDIO=$_tka_val ;;
        services.custom) TS_SVC_CUSTOM=$_tka_val ;;
        protocol.policy) TS_PROTOCOL_POLICY=$_tka_val ;;
        protocol.disable_tactics) TS_DISABLE_TACTICS=$_tka_val ;;
        version.project) TS_VERSION_PROJECT=$_tka_val ;;
        version.installed) TS_VERSION_INSTALLED=$_tka_val ;;
        version.previous) TS_VERSION_PREVIOUS=$_tka_val ;;
        version.rollback_available) TS_ROLLBACK_AVAILABLE=$_tka_val ;;
        memory.rss_kb) TS_RSS_KB=$_tka_val ;;
        autostart.enabled) TS_AUTOSTART_ENABLED=$_tka_val ;;
        http.enabled) TS_HTTP_ENABLED=$_tka_val ;;
        config.valid) TS_CONFIG_VALID=$_tka_val ;;
        ndm.capable) TS_NDM_CAPABLE=$_tka_val ;;
        *) ;;
    esac
}

tui_reset_status() {
    TS_INSTANCE="default"
    TS_STATE=UNKNOWN
    TS_SERVICE_RUNNING=0
    TS_SERVICE_STATE=""
    TS_SERVICE_PID=""
    TS_SERVICE_BACKOFF=""
    TS_CLIENT_RUNNING=0
    TS_CLIENT_UPTIME=""
    TS_ACTIVE_TUNNELS=""
    TS_TUNNEL_VERIFIED=0
    TS_TUNNEL_FRESH=0
    TS_TUNNEL_STALE=1
    TS_EXIT_IP=""
    TS_COUNTRY=""
    TS_SERVER_REGION=""
    TS_TUNNEL_POOL_SIZE="1"
    TS_TUNNEL_POOL_DEGRADED="0"
    TS_TUNNEL_POOL_UNIQUE_IPS="0"
    TS_GENERATION=""
    TS_TUNNEL_AGE=""
    TS_TUNNEL_LAST_RESULT=""
    TS_TUNNEL_LAST_REASON=""
    TS_TUNNEL_ERROR_CLASS=""
    TS_LAST_ERROR=""
    TS_LISTENER_PORT=""
    TS_LISTENER_STATE=""
    TS_WATCHDOG_ENABLED=""
    TS_WATCHDOG_MODE=""
    TS_WATCHDOG_DAEMON_RUNNING=0
    TS_WATCHDOG_TURBO=0
    TS_CHECKS_ENABLED=""
    TS_REGION_REQUESTED=""
    TS_REGION_POOL=""
    TS_REGION_ACTIVE=""
    TS_REGION_LAST_GOOD=""
    TS_SVC_YOUTUBE=""
    TS_SVC_GEMINI=""
    TS_SVC_AISTUDIO=""
    TS_SVC_CUSTOM=""
    TS_PROTOCOL_POLICY=""
    TS_DISABLE_TACTICS=0
    TS_VERSION_PROJECT=""
    TS_VERSION_INSTALLED=""
    TS_VERSION_PREVIOUS=""
    TS_ROLLBACK_AVAILABLE=0
    TS_RSS_KB=""
    TS_AUTOSTART_ENABLED=1
    TS_HTTP_ENABLED=0
    TS_CONFIG_VALID=1
    TS_NDM_CAPABLE=0
}

tui_load_status() {
    tui_reset_status
    TUI_LOAD_ERR=""
    TUI_LOAD_RC=0
    case "$TUI_BACKEND" in
        /*) [ -x "$TUI_BACKEND" ] || { TUI_LOAD_ERR="Backend executable not found: $TUI_BACKEND"; TUI_LOAD_RC=1; return 1; } ;;
        *) command -v "$TUI_BACKEND" >/dev/null 2>&1 || { TUI_LOAD_ERR="Backend executable not found: $TUI_BACKEND"; TUI_LOAD_RC=1; return 1; } ;;
    esac
    tui_backend_capture "$TUI_TMP/status.out" "$TUI_TMP/status.err" status --kv
    _tls_rc=$?
    if [ "$_tls_rc" -gt 1 ]; then
        tui_first_line "$TUI_TMP/status.err"
        if [ -n "$TUI_FIRST_LINE" ]; then
            TUI_LOAD_ERR=$TUI_FIRST_LINE
        else
            ui_t msg_backend_no_data
            TUI_LOAD_ERR=$UI_MSG
        fi
        TUI_LOAD_RC=1
        return 1
    fi
    if [ ! -s "$TUI_TMP/status.out" ]; then
        ui_t msg_backend_no_data
        TUI_LOAD_ERR=$UI_MSG
        TUI_LOAD_RC=1
        return 1
    fi
    while IFS= read -r _tls_line || [ -n "$_tls_line" ]; do
        _tls_line=${_tls_line%"$TUI_CR"}
        case "$_tls_line" in
            ''|'#'*) continue ;;
            *=*) ;;
            *) continue ;;
        esac
        _tls_key=${_tls_line%%=*}
        _tls_raw=${_tls_line#*=}
        case "$_tls_key" in
            ''|*[!a-z0-9_.]*) continue ;;
        esac
        if [ "${#_tls_key}" -gt 64 ]; then
            continue
        fi
        tui_kv_unescape "$_tls_raw"
        tui_kv_assign "$_tls_key" "$TUI_VALUE"
    done < "$TUI_TMP/status.out"
    return 0
}

tui_reload_or_die() {
    if tui_load_status; then
        return 0
    fi
    ui_restore_terminal
    printf '\n'
    ui_message_error "$TUI_LOAD_ERR"
    ui_t msg_retry_hint
    printf '  %s\n' "$UI_MSG"
    tui_exit_now 1
}

tui_tunnel_fresh_verified() {
    [ "$TS_TUNNEL_VERIFIED" = 1 ] && [ "$TS_TUNNEL_FRESH" = 1 ] && [ "$TS_TUNNEL_STALE" != 1 ]
}

tui_schema_load() {
    tui_backend_capture "$TUI_TMP/schema.tsv" "$TUI_TMP/schema.err" config schema
    _tsl_rc=$?
    if [ "$_tsl_rc" != 0 ] || [ ! -s "$TUI_TMP/schema.tsv" ]; then
        return 1
    fi
    return 0
}

tui_schema_find_key() {
    _tsfk_key=$1
    D_KEY=""
    D_VALUE=""
    D_DEFAULT=""
    D_ALLOWED=""
    D_EFFECT=""
    D_EDITABLE=0
    [ -r "$TUI_TMP/schema.tsv" ] || return 1
    while IFS="$TUI_TAB" read -r _tsfk_k _tsfk_v _tsfk_d _tsfk_a _tsfk_e _tsfk_ed || [ -n "$_tsfk_k" ]; do
        [ "$_tsfk_k" = "$_tsfk_key" ] || continue
        D_KEY=$_tsfk_k
        D_VALUE=$_tsfk_v
        D_DEFAULT=$_tsfk_d
        D_ALLOWED=$_tsfk_a
        D_EFFECT=$_tsfk_e
        D_EDITABLE=${_tsfk_ed:-1}
        return 0
    done < "$TUI_TMP/schema.tsv"
    return 1
}

# Sets D_* for the Nth row whose key is in the whitespace-separated filter.
tui_schema_select() {
    _tss_filter=$1
    _tss_want=$2
    _tss_i=0
    D_KEY=""
    D_VALUE=""
    D_DEFAULT=""
    D_ALLOWED=""
    D_EFFECT=""
    D_EDITABLE=0
    [ -r "$TUI_TMP/schema.tsv" ] || return 1
    while IFS="$TUI_TAB" read -r _tss_k _tss_v _tss_d _tss_a _tss_e _tss_ed || [ -n "$_tss_k" ]; do
        if [ "$_tss_filter" != all ]; then
            case " $_tss_filter " in
                *" $_tss_k "*) ;;
                *) continue ;;
            esac
        fi
        _tss_i=$((_tss_i + 1))
        if [ "$_tss_i" = "$_tss_want" ]; then
            D_KEY=$_tss_k
            D_VALUE=$_tss_v
            D_DEFAULT=$_tss_d
            D_ALLOWED=$_tss_a
            D_EFFECT=$_tss_e
            D_EDITABLE=${_tss_ed:-1}
            return 0
        fi
    done < "$TUI_TMP/schema.tsv"
    return 1
}

# ---------------------------------------------------------------------------
# Display helpers
# ---------------------------------------------------------------------------

tui_status_display() {
    case "$TS_STATE" in
        STOPPED)
            ui_t st_stopped; TUI_VAL="$UI_G_STOP $UI_MSG"; TUI_VSTYLE=dim ;;
        CONNECTING)
            ui_t st_connecting; TUI_VAL="$UI_G_CONNECTING $UI_MSG"; TUI_VSTYLE=warn ;;
        CONNECTED)
            ui_t st_connected; TUI_VAL="$UI_G_CONNECTED $UI_MSG"; TUI_VSTYLE=ok ;;
        RECONNECTING)
            ui_t st_reconnecting; TUI_VAL="$UI_G_CONNECTING $UI_MSG"; TUI_VSTYLE=warn ;;
        BACKOFF)
            ui_t st_backoff; TUI_VAL="$UI_G_WARN_STATE $UI_MSG"; TUI_VSTYLE=warn ;;
        UPSTREAM_DOWN)
            ui_t st_upstream_down; TUI_VAL="$UI_G_FAIL $UI_MSG"; TUI_VSTYLE=error ;;
        LOCAL_ERROR)
            ui_t st_local_error; TUI_VAL="$UI_G_FAIL $UI_MSG"; TUI_VSTYLE=error ;;
        UNKNOWN|*)
            ui_t st_unknown; TUI_VAL="$UI_G_UNKNOWN $UI_MSG"; TUI_VSTYLE=warn ;;
    esac
}

tui_region_display() {
    if tui_tunnel_fresh_verified && [ -n "$TS_COUNTRY" ] && tui_is_cc "$TS_COUNTRY"; then
        tui_country_label "$TS_COUNTRY"
        TUI_VAL=$TUI_COUNTRY_TEXT
        TUI_VSTYLE=""
        return 0
    fi
    if [ -n "$TS_REGION_REQUESTED" ] && tui_is_cc "$TS_REGION_REQUESTED"; then
        ui_t region_requested_prefix
        TUI_VAL="$UI_MSG $TS_REGION_REQUESTED"
        TUI_VSTYLE=dim
        return 0
    fi
    ui_t region_auto
    TUI_VAL=$UI_MSG
    TUI_VSTYLE=dim
}

tui_exit_ip_display() {
    if tui_tunnel_fresh_verified && [ -n "$TS_EXIT_IP" ]; then
        TUI_VAL=$TS_EXIT_IP
        TUI_VSTYLE=""
    else
        TUI_VAL=$UI_G_EMDASH
        TUI_VSTYLE=dim
    fi
}

tui_socks_display() {
    if tui_is_uint "$TS_LISTENER_PORT" && [ "$TS_LISTENER_PORT" -ge 1 ] 2>/dev/null && [ "$TS_LISTENER_PORT" -le 65535 ] 2>/dev/null; then
        TUI_VAL="127.0.0.1:$TS_LISTENER_PORT"
    else
        TUI_VAL=$UI_G_EMDASH
    fi
}

tui_uptime_display() {
    if [ "$TS_CLIENT_RUNNING" = 1 ] && tui_is_uint "$TS_CLIENT_UPTIME"; then
        TUI_VAL=$(ui_format_uptime "$TS_CLIENT_UPTIME")
    else
        TUI_VAL=$UI_G_EMDASH
    fi
}

tui_rss_display() {
    if tui_is_uint "$TS_RSS_KB"; then
        TUI_VAL=$(ui_format_mib "$TS_RSS_KB")
    else
        TUI_VAL=$UI_G_EMDASH
    fi
}

tui_watchdog_display() {
    case "$TS_WATCHDOG_ENABLED" in
        0)
            ui_t wd_disabled; TUI_VAL=$UI_MSG; TUI_VSTYLE=dim ;;
        1)
            if [ "$TS_WATCHDOG_MODE" = cron ]; then
                ui_t wd_cron; TUI_VAL=$UI_MSG; TUI_VSTYLE=warn
            elif [ "$TS_WATCHDOG_DAEMON_RUNNING" = 1 ]; then
                ui_t wd_active; TUI_VAL="$UI_G_OK $UI_MSG"; TUI_VSTYLE=ok
            elif [ "$TS_SERVICE_RUNNING" = 1 ]; then
                ui_t wd_inactive; TUI_VAL="$UI_G_WARN_STATE $UI_MSG"; TUI_VSTYLE=warn
            else
                ui_t wd_idle; TUI_VAL=$UI_MSG; TUI_VSTYLE=dim
            fi
            ;;
        *)
            ui_t wd_idle; TUI_VAL=$UI_MSG; TUI_VSTYLE=dim ;;
    esac
}

tui_human_error() {
    _the_code=$TS_LAST_ERROR
    if [ -z "$_the_code" ]; then _the_code=$TS_TUNNEL_LAST_REASON; fi
    if [ -z "$_the_code" ]; then _the_code=$TS_TUNNEL_ERROR_CLASS; fi
    _the_code=$(ui_sanitize "$_the_code")
    case "$_the_code" in
        client-exit-*)
            ui_t err_client_exit; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_run_logs; TUI_ACTION=$UI_MSG ;;
        curl-rc-6)
            ui_t err_dns; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_check_dns; TUI_ACTION=$UI_MSG ;;
        curl-rc-7)
            ui_t err_conn_failed; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_check_wan; TUI_ACTION=$UI_MSG ;;
        curl-rc-28)
            ui_t err_timeout; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_retry; TUI_ACTION=$UI_MSG ;;
        curl-rc-35|curl-rc-60)
            ui_t err_tls; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_run_diag; TUI_ACTION=$UI_MSG ;;
        curl-rc-*)
            ui_t err_generic; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_run_diag; TUI_ACTION=$UI_MSG ;;
        wan-probe-failed|http-*)
            ui_t err_upstream; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_check_wan; TUI_ACTION=$UI_MSG ;;
        listener-not-loopback|no-listener)
            ui_t err_listener; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_run_diag; TUI_ACTION=$UI_MSG ;;
        slow-*)
            ui_t err_slow; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_reconnect; TUI_ACTION=$UI_MSG ;;
        rotation-timeout-*|not-ready-*)
            ui_t err_not_ready; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_run_logs; TUI_ACTION=$UI_MSG ;;
        tunnel-*|google-denied)
            ui_t err_tunnel; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_check_tunnel; TUI_ACTION=$UI_MSG ;;
        '')
            ui_t err_generic; TUI_REASON=$UI_MSG
            ui_t act_run_conn_check; TUI_ACTION=$UI_MSG ;;
        *)
            ui_t err_generic; TUI_REASON="$UI_MSG ($_the_code)"
            ui_t act_run_diag; TUI_ACTION=$UI_MSG ;;
    esac
}

tui_header() {
    _thd_left=" psiphon-keenetic"
    if [ -n "${TS_INSTANCE:-}" ] && [ "$TS_INSTANCE" != "default" ]; then
        _thd_left=" psiphon-keenetic [$TS_INSTANCE]"
    fi
    _thd_ver=$TS_VERSION_PROJECT
    if [ -z "$_thd_ver" ]; then _thd_ver=$TS_VERSION_INSTALLED; fi
    tui_version_label "$_thd_ver"
    _thd_right=$TUI_VERSION_TEXT
    _thd_w=$UI_CARD_WIDTH
    if [ "$UI_CARD_COMPACT" = 1 ]; then _thd_w=$UI_WIDTH; fi
    _thd_lw=$(ui_width "$_thd_left")
    _thd_rw=$(ui_width "$_thd_right")
    _thd_sp=$((_thd_w - _thd_lw - _thd_rw))
    if [ "$_thd_sp" -lt 1 ]; then _thd_sp=1; fi
    if [ "$UI_COLOR" = 1 ]; then
        printf '%s%s%s%s%s%s%s\n' "$UI_C_TITLE" "$_thd_left" "$UI_C_RESET" \
            "$(ui_repeat ' ' "$_thd_sp")" "$UI_C_DIM" "$_thd_right" "$UI_C_RESET"
    else
        printf '%s%s%s\n' "$_thd_left" "$(ui_repeat ' ' "$_thd_sp")" "$_thd_right"
    fi
}

tui_list_row_text() {
    # Sets TUI_ROW_TEXT to a 41-ish-column settings row content.
    _tlr_num=${1:-}
    _tlr_label=$(ui_sanitize "${2:-}")
    _tlr_value=$(ui_sanitize "${3:-}")
    case "$_tlr_num" in
        ?) _tlr_nw=" $_tlr_num" ;;
        *) _tlr_nw=$_tlr_num ;;
    esac
    _tlr_lw=18
    _tlr_vw=17
    if [ "$UI_CARD_WIDTH" != 45 ] && [ "$UI_CARD_COMPACT" = 0 ]; then
        _tlr_vw=$((UI_CARD_CONTENT - 1 - 2 - 2 - _tlr_lw - 1))
        if [ "$_tlr_vw" -lt 4 ]; then _tlr_vw=4; fi
    fi
    _tlr_l=$(ui_truncate "$_tlr_label" "$_tlr_lw")
    _tlr_l=$(ui_pad "$_tlr_l" "$_tlr_lw")
    _tlr_v=$(ui_truncate "$_tlr_value" "$_tlr_vw")
    TUI_ROW_TEXT="${_tlr_nw}  ${_tlr_l} ${_tlr_v}"
}

tui_format_setting_value() {
    _tfsv_key=${1:-}
    _tfsv_val=$(ui_sanitize "${2:-}")
    case "$_tfsv_key" in
        HTTP_ENABLED|WATCHDOG_ENABLED|AUTOSTART_ENABLED)
            case "$_tfsv_val" in
                1) ui_t enabled; TUI_SETTING_DISPLAY=$UI_MSG ;;
                0) ui_t disabled; TUI_SETTING_DISPLAY=$UI_MSG ;;
                *) TUI_SETTING_DISPLAY=$_tfsv_val ;;
            esac ;;
        BULK_TEST_MB)
            if [ "$_tfsv_val" = 0 ]; then
                ui_t off; TUI_SETTING_DISPLAY="0 MB ($UI_MSG)"
            else
                TUI_SETTING_DISPLAY="$_tfsv_val MB"
            fi ;;
        MIN_THROUGHPUT_KBPS) TUI_SETTING_DISPLAY="$_tfsv_val KB/s" ;;
        DPI_PROTECTION)
            case "$_tfsv_val" in
                default) ui_t dpi_default; TUI_SETTING_DISPLAY=$UI_MSG ;;
                experimental) ui_t dpi_experimental; TUI_SETTING_DISPLAY=$UI_MSG ;;
                *) TUI_SETTING_DISPLAY=$_tfsv_val ;;
            esac ;;
        CHECK_INTERVAL_SEC|RETRY_INTERVAL_SEC|STARTUP_GRACE_SEC|GOOGLE_CHECK_INTERVAL_SEC|ROTATE_TIMEOUT_SEC|TUNNEL_READY_TIMEOUT_SEC|POST_ROTATE_POLL_SEC)
            TUI_SETTING_DISPLAY="$_tfsv_val s" ;;
        LOG_MAX_KB|LOG_KEEP_KB) TUI_SETTING_DISPLAY="$_tfsv_val KB" ;;
        '') : ;;
        *) TUI_SETTING_DISPLAY=$_tfsv_val ;;
    esac
}

tui_setting_label() {
    _tslb_key=${1:-}
    ui_t "cfg_$_tslb_key"
    TUI_SETTING_LABEL=$UI_MSG
}

tui_i18n_row() {
    _ti18_lkey=$1
    _ti18_vkey=$2
    _ti18_style=${3:-}
    ui_t "$_ti18_lkey"; _ti18_l=$UI_MSG
    ui_t "$_ti18_vkey"; _ti18_v=$UI_MSG
    ui_card_row "$_ti18_l" "$_ti18_v" "$_ti18_style"
}

tui_i18n_wrap() {
    _ti18w_lkey=$1
    _ti18w_vkey=$2
    ui_t "$_ti18w_lkey"; _ti18w_l=$UI_MSG
    ui_t "$_ti18w_vkey"; _ti18w_v=$UI_MSG
    ui_card_wrap "$_ti18w_l" "$_ti18w_v"
}

# ---------------------------------------------------------------------------
# Screen drawing (no side effects; safe for golden render tests)
# ---------------------------------------------------------------------------

tui_draw_main() {
    tui_header
    printf '\n'
    ui_t title_connection; ui_card_begin "$UI_MSG"
    tui_status_display
    ui_t status; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
    tui_region_display
    ui_t region; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
    tui_exit_ip_display
    ui_t exit_ip; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
    tui_socks_display
    ui_t socks5; ui_card_row "$UI_MSG" "$TUI_VAL"
    tui_uptime_display
    ui_t uptime; ui_card_row "$UI_MSG" "$TUI_VAL"
    case "$TS_STATE" in
        BACKOFF|UPSTREAM_DOWN|LOCAL_ERROR)
            tui_human_error
            ui_t reason; ui_card_wrap "$UI_MSG" "$TUI_REASON"
            ui_t action; ui_card_wrap "$UI_MSG" "$TUI_ACTION"
            ;;
        UNKNOWN)
            ui_t action; _tdm_act_lbl=$UI_MSG
            ui_t act_run_conn_check; _tdm_act_val=$UI_MSG
            ui_card_wrap "$_tdm_act_lbl" "$_tdm_act_val"
            ;;
    esac
    ui_card_end
    ui_t title_system; ui_card_begin "$UI_MSG"
    tui_rss_display
    ui_t memory_rss; ui_card_row "$UI_MSG" "$TUI_VAL"
    tui_watchdog_display
    ui_t watchdog; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
    ui_card_end
    if [ "$TS_STATE" = CONNECTING ]; then
        printf '\n'
        ui_t hint_connecting; _tdm_hint=$UI_MSG
        if [ "$UI_COLOR" = 1 ]; then
            printf '  %s%s%s\n' "$UI_C_DIM" "$_tdm_hint" "$UI_C_RESET"
        else
            printf '  %s\n' "$_tdm_hint"
        fi
    fi
    printf '\n'
    ui_t menu_connection; ui_menu_item 1 "$UI_MSG"
    ui_t menu_settings; ui_menu_item 2 "$UI_MSG"
    ui_t menu_diagnostics; ui_menu_item 3 "$UI_MSG"
    ui_t menu_update; ui_menu_item 4 "$UI_MSG"
    ui_t menu_uninstall; ui_menu_item 5 "$UI_MSG"
    printf '\n'
    ui_t menu_exit; ui_menu_item 0 "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_action
}

tui_draw_connection() {
    ui_t title_connection; ui_card_begin "$UI_MSG"
    tui_status_display
    ui_t status; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
    tui_region_display
    ui_t region; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
    if [ -n "$TS_SERVER_REGION" ]; then
        ui_t server_region; ui_card_row "$UI_MSG" "$TS_SERVER_REGION"
    fi
    if [ -n "$TS_ACTIVE_TUNNELS" ]; then
        _tdc_at="$TS_ACTIVE_TUNNELS"
        if tui_is_uint "${TS_TUNNEL_POOL_SIZE:-1}" && [ "${TS_TUNNEL_POOL_SIZE:-1}" -gt 1 ] 2>/dev/null; then
            _tdc_at="${_tdc_at}/${TS_TUNNEL_POOL_SIZE}"
            [ "${TS_TUNNEL_POOL_DEGRADED:-0}" = 1 ] && _tdc_at="${_tdc_at} (degraded)"
            if tui_is_uint "${TS_TUNNEL_POOL_UNIQUE_IPS:-0}" && [ "${TS_TUNNEL_POOL_UNIQUE_IPS:-0}" -gt 0 ] 2>/dev/null; then
                _tdc_at="${_tdc_at} ${TS_TUNNEL_POOL_UNIQUE_IPS}ip"
            fi
        fi
        ui_t active_tunnels; ui_card_row "$UI_MSG" "$_tdc_at"
    fi
    if [ -n "$TS_REGION_POOL" ]; then
        _tdc_pool=$TS_REGION_POOL
        if [ -n "$TS_REGION_LAST_GOOD" ]; then
            _tdc_pool="$_tdc_pool (last:$TS_REGION_LAST_GOOD)"
        fi
        ui_t region_pool; ui_card_row "$UI_MSG" "$_tdc_pool"
    fi
    tui_exit_ip_display
    ui_t exit_ip; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
    if [ -n "$TS_CHECKS_ENABLED" ] || [ -n "$TS_SVC_YOUTUBE" ] || [ -n "$TS_SVC_GEMINI" ] || [ -n "$TS_SVC_AISTUDIO" ] || [ -n "$TS_SVC_CUSTOM" ]; then
        _tdc_svcs=""
        [ -n "$TS_SVC_YOUTUBE" ] && _tdc_svcs="${_tdc_svcs:+$_tdc_svcs }youtube:$TS_SVC_YOUTUBE"
        [ -n "$TS_SVC_GEMINI" ] && _tdc_svcs="${_tdc_svcs:+$_tdc_svcs }gemini:$TS_SVC_GEMINI"
        [ -n "$TS_SVC_AISTUDIO" ] && _tdc_svcs="${_tdc_svcs:+$_tdc_svcs }aistudio:$TS_SVC_AISTUDIO"
        [ -n "$TS_SVC_CUSTOM" ] && _tdc_svcs="${_tdc_svcs:+$_tdc_svcs }custom:$TS_SVC_CUSTOM"
        [ -n "$_tdc_svcs" ] || _tdc_svcs=$TS_CHECKS_ENABLED
        ui_t services; ui_card_row "$UI_MSG" "$_tdc_svcs"
    fi
    ui_card_end
    printf '\n'
    if [ "$TS_SERVICE_RUNNING" = 1 ]; then
        ui_t conn_stop; ui_menu_item 1 "$UI_MSG"
    else
        ui_t conn_start; ui_menu_item 1 "$UI_MSG"
    fi
    ui_t conn_reconnect; ui_menu_item 2 "$UI_MSG"
    ui_t conn_select_region; ui_menu_item 3 "$UI_MSG"
    ui_t conn_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_action
}

tui_draw_region() {
    ui_t conn_select_region; ui_card_begin "$UI_MSG"
    if [ -n "$TS_REGION_REQUESTED" ] && tui_is_cc "$TS_REGION_REQUESTED"; then
        tui_country_label "$TS_REGION_REQUESTED"
        _tdr_req=$TUI_COUNTRY_TEXT
    else
        ui_t region_auto; _tdr_req=$UI_MSG
    fi
    ui_t request; ui_card_row "$UI_MSG" "$_tdr_req"
    if tui_tunnel_fresh_verified && [ -n "$TS_COUNTRY" ] && tui_is_cc "$TS_COUNTRY"; then
        tui_country_label "$TS_COUNTRY"
        _tdr_act=$TUI_COUNTRY_TEXT
    else
        ui_t not_verified; _tdr_act=$UI_MSG
    fi
    ui_t actual_exit; ui_card_row "$UI_MSG" "$_tdr_act"
    if [ -n "$TS_REGION_REQUESTED" ] && tui_is_cc "$TS_REGION_REQUESTED"; then
        ui_t manual; _tdr_mode=$UI_MSG
    else
        ui_t automatic; _tdr_mode=$UI_MSG
    fi
    ui_t mode; ui_card_row "$UI_MSG" "$_tdr_mode"
    if [ -n "$TS_REGION_POOL" ]; then
        ui_t region_pool; ui_card_row "$UI_MSG" "$TS_REGION_POOL"
    fi
    ui_t confirmed; _tdr_clbl=$UI_MSG
    if [ "$TUI_R_VALID" = 1 ]; then
        ui_card_wrap "$_tdr_clbl" "$TUI_R_REGIONS"
    elif [ "$TUI_R_REASON" = stale ]; then
        ui_t region_stale; ui_card_wrap "$_tdr_clbl" "$UI_MSG"
    else
        ui_t region_not_reported; ui_card_wrap "$_tdr_clbl" "$UI_MSG"
    fi
    ui_card_end
    printf '\n'
    ui_t region_automatic_mode; ui_menu_item 1 "$UI_MSG"
    if [ "$TUI_R_VALID" = 1 ]; then
        _tdr_i=1
        _tdr_rest="$TUI_R_REGIONS"
        while [ -n "$_tdr_rest" ]; do
            case "$_tdr_rest" in
                *' '*)
                    _tdr_code=${_tdr_rest%% *}
                    _tdr_rest=${_tdr_rest#* }
                    ;;
                *)
                    _tdr_code=$_tdr_rest
                    _tdr_rest=""
                    ;;
            esac
            [ -n "$_tdr_code" ] || continue
            _tdr_i=$((_tdr_i + 1))
            if tui_is_cc "$_tdr_code"; then
                tui_country_label "$_tdr_code"
                _tdr_item=$TUI_COUNTRY_TEXT
            else
                _tdr_item=$_tdr_code
            fi
            ui_menu_item "$_tdr_i" "$_tdr_item"
        done
    fi
    ui_t region_enter_code; ui_menu_item c "$UI_MSG"
    ui_t conn_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_region
}

tui_draw_settings() {
    tui_title_line title_settings
    printf '\n'
    ui_t settings_proxy; ui_menu_item 1 "$UI_MSG"
    ui_t settings_watchdog; ui_menu_item 2 "$UI_MSG"
    ui_t settings_memory; ui_menu_item 3 "$UI_MSG"
    ui_t settings_autostart; ui_menu_item 4 "$UI_MSG"
    ui_t settings_export; ui_menu_item 5 "$UI_MSG"
    if [ "${TS_NDM_CAPABLE:-0}" = 1 ]; then
        ui_t settings_ndm; ui_menu_item 6 "$UI_MSG"
    fi
    ui_t settings_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_action
}

tui_draw_proxy_settings() {
    ui_t title_proxy; ui_card_begin "$UI_MSG"
    if tui_schema_find_key SOCKS_PORT; then
        _tdp_socks="127.0.0.1:$D_VALUE"
    else
        _tdp_socks=$UI_G_EMDASH
    fi
    ui_t socks5; ui_card_row "$UI_MSG" "$_tdp_socks"
    if tui_schema_find_key HTTP_ENABLED && [ "$D_VALUE" = 1 ]; then
        ui_t enabled; _tdp_http=$UI_MSG
    else
        ui_t disabled; _tdp_http=$UI_MSG
    fi
    ui_t http_proxy; ui_card_row "$UI_MSG" "$_tdp_http"
    if tui_schema_find_key SSH_CHANNEL_WINDOW; then
        _tdp_ssh="$D_VALUE"
    else
        _tdp_ssh=$UI_G_EMDASH
    fi
    ui_t ssh_window; ui_card_row "$UI_MSG" "$_tdp_ssh"
    ui_card_end
    printf '\n'
    _tdp_filter="SOCKS_PORT HTTP_ENABLED HTTP_PORT SSH_CHANNEL_WINDOW PROTOCOL_POLICY DISABLE_TACTICS DPI_PROTECTION"
    _tdp_i=0
    while IFS="$TUI_TAB" read -r _tdp_k _tdp_v _tdp_d _tdp_a _tdp_e _tdp_ed || [ -n "$_tdp_k" ]; do
        case " $_tdp_filter " in *" $_tdp_k "*) ;; *) continue ;; esac
        _tdp_i=$((_tdp_i + 1))
        tui_setting_label "$_tdp_k"
        tui_format_setting_value "$_tdp_k" "$_tdp_v"
        _tdp_val=$TUI_SETTING_DISPLAY
        if [ "$_tdp_k" = HTTP_PORT ] && tui_schema_find_key HTTP_ENABLED && [ "$D_VALUE" = 0 ]; then
            ui_t disabled; _tdp_val="$TUI_SETTING_DISPLAY ($UI_MSG)"
        fi
        _tdp_lbl=$(ui_truncate "$TUI_SETTING_LABEL" 22)
        _tdp_lbl=$(ui_pad "$_tdp_lbl" 22)
        ui_menu_item "$_tdp_i" "$_tdp_lbl" "$_tdp_val"
    done < "$TUI_TMP/schema.tsv"
    ui_t settings_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_setting
}

tui_draw_watchdog_settings() {
    _tdw_filter="WATCHDOG_ENABLED WATCHDOG_MODE WATCHDOG_PROFILE CHECK_INTERVAL_SEC STABLE_CHECK_INTERVAL_SEC RETRY_INTERVAL_SEC STARTUP_GRACE_SEC DENY_REGIONS REGION_POOL REGION_POOL_FALLBACK_AUTO FAIL_THRESHOLD TURBO_MODE BULK_TEST_MB MIN_THROUGHPUT_KBPS GOOGLE_CHECK_INTERVAL_SEC CHECK_YOUTUBE YOUTUBE_CHECK_INTERVAL_SEC SEEK_GL_RU CHECK_GEMINI GEMINI_CHECK_INTERVAL_SEC CHECK_AISTUDIO AISTUDIO_CHECK_INTERVAL_SEC CHECK_CUSTOM CUSTOM_CHECK_URL CUSTOM_CHECK_ROTATE ROTATE_TIMEOUT_SEC TUNNEL_READY_TIMEOUT_SEC POST_ROTATE_POLL_SEC MAX_IMMEDIATE_ROTATIONS MAX_ROTATIONS_PER_HOUR LOG_MAX_KB LOG_KEEP_KB"
    ui_t title_watchdog; ui_card_begin "$UI_MSG"
    _tdw_i=0
    while IFS="$TUI_TAB" read -r _tdw_k _tdw_v _tdw_d _tdw_a _tdw_e _tdw_ed || [ -n "$_tdw_k" ]; do
        case " $_tdw_filter " in *" $_tdw_k "*) ;; *) continue ;; esac
        _tdw_i=$((_tdw_i + 1))
        tui_setting_label "$_tdw_k"
        tui_format_setting_value "$_tdw_k" "$_tdw_v"
        tui_list_row_text "$_tdw_i" "$TUI_SETTING_LABEL" "$TUI_SETTING_DISPLAY"
        ui_card_list_row "$TUI_ROW_TEXT"
    done < "$TUI_TMP/schema.tsv"
    tui_list_row_text b "$(ui_t settings_back; printf '%s' "$UI_MSG")" ""
    ui_card_list_row "$TUI_ROW_TEXT"
    ui_card_end
    printf '\n'
    tui_prompt_only prompt_select_setting
}

tui_draw_memory_settings() {
    ui_t title_memory; ui_card_begin "$UI_MSG"
    if tui_schema_find_key GOMEMLIMIT; then
        _tdm_gm=$D_VALUE
    else
        _tdm_gm=$UI_G_EMDASH
    fi
    ui_t memory_limit; ui_card_row "$UI_MSG" "$_tdm_gm"
    ui_t memory_gogc; ui_card_row "GOGC" "$UI_MSG"
    tui_rss_display
    ui_t rss; ui_card_row "$UI_MSG" "$TUI_VAL"
    ui_card_end
    printf '\n'
    if tui_schema_find_key GOMEMLIMIT; then
        tui_setting_label GOMEMLIMIT
        _tdm_lbl=$(ui_truncate "$TUI_SETTING_LABEL" 28)
        _tdm_lbl=$(ui_pad "$_tdm_lbl" 28)
        ui_menu_item 1 "$_tdm_lbl" "$D_VALUE"
    fi
    ui_t settings_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_setting
}

tui_draw_autostart() {
    ui_t title_autostart; ui_card_begin "$UI_MSG"
    if [ "$TS_AUTOSTART_ENABLED" = 1 ]; then
        ui_t enabled; _tda_state=$UI_MSG
    else
        ui_t disabled; _tda_state=$UI_MSG
    fi
    ui_t state; ui_card_row "$UI_MSG" "$_tda_state"
    tui_i18n_row mechanism autostart_mechanism
    tui_i18n_row applies effect_boot_only
    ui_t autostart_note
    ui_card_text "$UI_MSG"
    ui_card_end
    printf '\n'
    if [ "$TS_AUTOSTART_ENABLED" = 1 ]; then
        ui_t autostart_disable; ui_menu_item 1 "$UI_MSG"
    else
        ui_t autostart_enable; ui_menu_item 1 "$UI_MSG"
    fi
    ui_t settings_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_action
}

tui_draw_export() {
    ui_t title_settings; _tde_a=$UI_MSG
    ui_t menu_sep; _tde_s=$UI_MSG
    ui_t export_title; _tde_b=$UI_MSG
    if [ "$UI_COLOR" = 1 ]; then
        printf ' %s%s%s %s%s%s\n\n' "$UI_C_TITLE" "$_tde_a" "$UI_C_RESET" "$UI_C_DIM" "$_tde_s $_tde_b" "$UI_C_RESET"
    else
        printf ' %s %s %s\n\n' "$_tde_a" "$_tde_s" "$_tde_b"
    fi
    ui_t export_socks5; ui_menu_item 1 "$UI_MSG"
    ui_t export_http; _tde_http=$UI_MSG
    ui_t disabled; _tde_dis=$UI_MSG
    if [ "$TS_HTTP_ENABLED" != 1 ]; then
        ui_menu_item 2 "$_tde_http" "(${_tde_dis})"
    else
        ui_menu_item 2 "$_tde_http"
    fi
    ui_t export_singbox; ui_menu_item 3 "$UI_MSG"
    ui_t export_xray; ui_menu_item 4 "$UI_MSG"
    ui_t export_save; ui_menu_item 5 "$UI_MSG"
    ui_t settings_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_format
}

tui_draw_diagnostics() {
    ui_t title_diagnostics; ui_card_begin "$UI_MSG"
    tui_status_display
    ui_t status; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
    if tui_tunnel_fresh_verified && tui_is_uint "$TS_TUNNEL_AGE"; then
        ui_tf age_ago "$TS_TUNNEL_AGE"; _tdd_check=$UI_MSG
    else
        ui_t not_verified; _tdd_check=$UI_MSG
    fi
    ui_t last_check; ui_card_row "$UI_MSG" "$_tdd_check"
    if tui_is_uint "$TS_LISTENER_PORT" && [ "$TS_LISTENER_PORT" -ge 1 ] 2>/dev/null; then
        _tdd_list="127.0.0.1:$TS_LISTENER_PORT"
        if [ -n "$TS_LISTENER_STATE" ]; then _tdd_list="$_tdd_list ($TS_LISTENER_STATE)"; fi
    else
        _tdd_list=$UI_G_EMDASH
    fi
    ui_t listener; ui_card_row "$UI_MSG" "$_tdd_list"
    ui_card_end
    printf '\n'
    ui_t diag_check; ui_menu_item 1 "$UI_MSG"
    ui_t diag_speedtest; ui_menu_item 2 "$UI_MSG"
    ui_t diag_logs; ui_menu_item 3 "$UI_MSG"
    ui_t diag_doctor; ui_menu_item 4 "$UI_MSG"
    ui_t diag_report; ui_menu_item 5 "$UI_MSG"
    ui_t diag_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_action
}

tui_draw_speedtest_size() {
    ui_t speedtest_title; ui_card_begin "$UI_MSG"
    tui_i18n_row path speedtest_path_value
    tui_socks_display
    ui_t target; ui_card_row "$UI_MSG" "$TUI_VAL"
    tui_status_display
    ui_t status; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
    ui_card_end
    printf '\n'
    ui_menu_item 1 "1 MiB"
    ui_menu_item 2 "5 MiB" "(default)"
    ui_menu_item 3 "10 MiB"
    ui_t conn_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_size
}

tui_draw_logs() {
    tui_title_line logs_title
    printf '\n'
    ui_t log_client; ui_menu_item 1 "$UI_MSG"
    ui_t log_supervisor; ui_menu_item 2 "$UI_MSG"
    ui_t log_watchdog; ui_menu_item 3 "$UI_MSG"
    ui_t log_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_log
}

tui_draw_update() {
    ui_t update_title; ui_card_begin "$UI_MSG"
    _tdu_inst=$TS_VERSION_INSTALLED
    if [ -z "$_tdu_inst" ]; then _tdu_inst=$TS_VERSION_PROJECT; fi
    tui_version_label "$_tdu_inst"
    ui_t installed; ui_card_row "$UI_MSG" "$TUI_VERSION_TEXT"
    case "$TUI_LATEST_STATE" in
        available)
            tui_version_label "$TUI_LATEST_VERSION"
            ui_tf update_available "$TUI_VERSION_TEXT"
            _tdu_latest=$UI_MSG ;;
        uptodate)
            ui_t up_to_date; _tdu_latest=$UI_MSG ;;
        error)
            ui_t latest_error; _tdu_latest=$UI_MSG ;;
        *)
            ui_t not_checked; _tdu_latest=$UI_MSG ;;
    esac
    ui_t latest; ui_card_row "$UI_MSG" "$_tdu_latest"
    if [ "$TS_ROLLBACK_AVAILABLE" = 1 ] && [ -n "$TS_VERSION_PREVIOUS" ]; then
        tui_version_label "$TS_VERSION_PREVIOUS"
        ui_t rollback_available_prefix; _tdu_rb="$UI_MSG: $TUI_VERSION_TEXT"
    else
        ui_t not_available; _tdu_rb=$UI_MSG
    fi
    ui_t rollback; ui_card_row "$UI_MSG" "$_tdu_rb"
    ui_card_end
    printf '\n'
    ui_t update_check; ui_menu_item 1 "$UI_MSG"
    ui_t update_install; ui_menu_item 2 "$UI_MSG"
    ui_t update_rollback; ui_menu_item 3 "$UI_MSG"
    ui_t update_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_action
}

tui_draw_uninstall() {
    ui_t uninstall_title; ui_card_begin "$UI_MSG"
    if [ "$TS_SERVICE_RUNNING" = 1 ]; then
        ui_t will_stop; _tdu2_svc=$UI_MSG
    else
        ui_t st_stopped; _tdu2_svc=$UI_MSG
    fi
    ui_t service; ui_card_row "$UI_MSG" "$_tdu2_svc"
    ui_t install; ui_card_row "$UI_MSG" "/opt/lib/psiphon/$TS_VERSION_INSTALLED"
    ui_card_end
    printf '\n'
    ui_t uninstall_keep; ui_menu_item 1 "$UI_MSG"
    ui_t uninstall_keep_label; _tdu2_keep=$UI_MSG
    ui_t uninstall_keep_line1; _tdu2_l1=$UI_MSG
    ui_t uninstall_keep_line2; _tdu2_l2=$UI_MSG
    ui_t uninstall_remove_label; _tdu2_rem=$UI_MSG
    ui_t uninstall_keep_remove_short; _tdu2_r1=$UI_MSG
    _tdu2_kl=$(ui_pad "$_tdu2_keep" 7)
    _tdu2_rl=$(ui_pad "$_tdu2_rem" 7)
    printf '     %s  %s\n' "$_tdu2_kl" "$_tdu2_l1"
    printf '     %s  %s\n' "$(ui_repeat ' ' 7)" "$_tdu2_l2"
    printf '     %s  %s\n' "$_tdu2_rl" "$_tdu2_r1"
    printf '\n'
    ui_t uninstall_complete; ui_menu_item 2 "$UI_MSG"
    ui_t uninstall_complete_remove_short; _tdu2_r2=$UI_MSG
    _tdu2_rl2=$(ui_pad "$_tdu2_rem" 7)
    printf '     %s  %s\n' "$_tdu2_rl2" "$_tdu2_r2"
    printf '\n'
    ui_t uninstall_back; ui_menu_item b "$UI_MSG"
    printf '\n'
    tui_prompt_only prompt_select_action
}

# ---------------------------------------------------------------------------
# Region state (with freshness/generation validation)
# ---------------------------------------------------------------------------

tui_load_regions() {
    TUI_R_CONFIRMED=0
    TUI_R_GENERATION=""
    TUI_R_STALE=1
    TUI_R_REGIONS=""
    TUI_R_VALID=0
    TUI_R_REASON=not_reported
    tui_backend_capture "$TUI_TMP/regions.out" "$TUI_TMP/regions.err" regions
    _tlr_rc=$?
    if [ "$_tlr_rc" != 0 ] || [ ! -s "$TUI_TMP/regions.out" ]; then
        TUI_R_REASON=not_reported
        return 0
    fi
    while IFS= read -r _tlr_line || [ -n "$_tlr_line" ]; do
        _tlr_line=${_tlr_line%"$TUI_CR"}
        case "$_tlr_line" in
            ''|'#'*) continue ;;
            *=*) ;;
            *) continue ;;
        esac
        _tlr_k=${_tlr_line%%=*}
        _tlr_v=${_tlr_line#*=}
        case "$_tlr_k" in
            confirmed) TUI_R_CONFIRMED=$_tlr_v ;;
            generation) TUI_R_GENERATION=$_tlr_v ;;
            stale) TUI_R_STALE=$_tlr_v ;;
            regions) TUI_R_REGIONS=$_tlr_v ;;
            *) ;;
        esac
    done < "$TUI_TMP/regions.out"
    # Validate codes and cap list length.
    _tlr_clean=""
    _tlr_count=0
    _tlr_rest=$TUI_R_REGIONS
    while [ -n "$_tlr_rest" ]; do
        case "$_tlr_rest" in
            *' '*)
                _tlr_code=${_tlr_rest%% *}
                _tlr_rest=${_tlr_rest#* }
                ;;
            *)
                _tlr_code=$_tlr_rest
                _tlr_rest=""
                ;;
        esac
        case "$_tlr_code" in ''|*[!A-Z]*) continue ;; esac
        if [ "${#_tlr_code}" != 2 ]; then continue; fi
        if [ "$_tlr_count" -ge 64 ]; then break; fi
        if [ -z "$_tlr_clean" ]; then
            _tlr_clean=$_tlr_code
        else
            _tlr_clean="$_tlr_clean $_tlr_code"
        fi
        _tlr_count=$((_tlr_count + 1))
    done
    TUI_R_REGIONS=$_tlr_clean
    if [ "$TUI_R_CONFIRMED" != 1 ]; then
        TUI_R_REASON=not_reported
        return 0
    fi
    if [ "$TUI_R_STALE" = 1 ] || [ -z "$TUI_R_REGIONS" ]; then
        if [ "$TUI_R_STALE" = 1 ]; then TUI_R_REASON=stale; else TUI_R_REASON=not_reported; fi
        return 0
    fi
    if [ -z "$TS_GENERATION" ] || [ -z "$TUI_R_GENERATION" ] || [ "$TUI_R_GENERATION" != "$TS_GENERATION" ]; then
        TUI_R_REASON=stale
        return 0
    fi
    TUI_R_VALID=1
    TUI_R_REASON=""
    return 0
}

# ---------------------------------------------------------------------------
# Action result screens (restore terminal before every result/error)
# ---------------------------------------------------------------------------

tui_do_start_stop() {
    _tdss_cmd=$1
    tui_backend_capture "$TUI_TMP/action.out" "$TUI_TMP/action.err" "$_tdss_cmd"
    _tdss_rc=$?
    if [ "$_tdss_rc" = 130 ] || [ "$_tdss_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        ui_restore_terminal
        printf '\n'
        ui_t msg_cancelled
        ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    ui_restore_terminal
    if [ "$_tdss_rc" = 0 ]; then
        tui_reload_or_die
        ui_t title_service; _tdss_title=$UI_MSG
        ui_t result; _tdss_rlbl=$UI_MSG
        printf '\n'
        ui_card_begin "$_tdss_title"
        if [ "$_tdss_cmd" = start ]; then
            ui_t act_start_requested; _tdss_res="$UI_G_OK $UI_MSG"
        else
            ui_t act_stopped; _tdss_res="$UI_G_OK $UI_MSG"
        fi
        ui_card_row "$_tdss_rlbl" "$_tdss_res" ok
        if [ "$_tdss_cmd" = start ]; then
            tui_status_display
            ui_t state; ui_card_row "$UI_MSG" "$TUI_VAL" "$TUI_VSTYLE"
            ui_t note; _tdss_lbl=$UI_MSG
            ui_t act_start_note; ui_card_wrap "$_tdss_lbl" "$UI_MSG"
        fi
        ui_card_end
        tui_pause_enter
    else
        tui_first_line "$TUI_TMP/action.err"
        _tdss_reason=$TUI_FIRST_LINE
        if [ -z "$_tdss_reason" ]; then
            ui_t err_service; _tdss_reason=$UI_MSG
        fi
        ui_t act_try_again; _tdss_act=$UI_MSG
        tui_show_error_panel "$_tdss_reason" "$_tdss_act"
    fi
    TUI_SIGNAL=0
    return 0
}

tui_do_reconnect() {
    if [ "$TS_SERVICE_RUNNING" != 1 ]; then
        ui_restore_terminal
        printf '\n'
        ui_t msg_service_stopped_start_first; _tdr_msg=$UI_MSG
        ui_t act_try_again >/dev/null 2>&1 || true
        ui_message_warn "$_tdr_msg"
        tui_pause_enter
        return 0
    fi
    tui_backend_capture "$TUI_TMP/action.out" "$TUI_TMP/action.err" rotate
    _tdrc_rc=$?
    if [ "$_tdrc_rc" = 130 ] || [ "$_tdrc_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        ui_restore_terminal
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    ui_restore_terminal
    if [ "$_tdrc_rc" = 0 ]; then
        tui_reload_or_die
        ui_t act_reconnect_title; _tdrc_title=$UI_MSG
        ui_t result; _tdrc_rlbl=$UI_MSG
        printf '\n'
        ui_card_begin "$_tdrc_title"
        ui_t act_new_client
        ui_card_row "$_tdrc_rlbl" "$UI_G_OK $UI_MSG" ok
        ui_t generation; ui_card_row "$UI_MSG" "$TS_GENERATION"
        tui_i18n_wrap note act_reconnect_note
        ui_card_end
        tui_pause_enter
    else
        tui_first_line "$TUI_TMP/action.err"
        _tdrc_reason=$TUI_FIRST_LINE
        if [ -z "$_tdrc_reason" ]; then
            ui_t err_service; _tdrc_reason=$UI_MSG
        fi
        ui_t act_try_again; _tdrc_act=$UI_MSG
        tui_show_error_panel "$_tdrc_reason" "$_tdrc_act"
    fi
    TUI_SIGNAL=0
    return 0
}

tui_do_region_change() {
    _tdrc2_arg=$1
    tui_backend_capture "$TUI_TMP/action.out" "$TUI_TMP/action.err" region "$_tdrc2_arg"
    _tdrc2_rc=$?
    if [ "$_tdrc2_rc" = 130 ] || [ "$_tdrc2_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        ui_restore_terminal
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    _tdrc2_was_running=$TS_SERVICE_RUNNING
    ui_restore_terminal
    if [ "$_tdrc2_rc" = 0 ]; then
        tui_reload_or_die
        ui_t region_title; _tdrc2_title=$UI_MSG
        ui_t region_saved_label; _tdrc2_lbl=$UI_MSG
        printf '\n'
        ui_card_begin "$_tdrc2_title"
        if [ "$_tdrc2_arg" = auto ]; then
            ui_t region_auto; _tdrc2_saved=$UI_MSG
        else
            _tdrc2_saved=$_tdrc2_arg
        fi
        ui_card_row "$_tdrc2_lbl" "$_tdrc2_saved"
        if [ "$_tdrc2_was_running" = 1 ]; then
            ui_t region_result_running; ui_card_text "$UI_MSG"
        else
            ui_t region_result_stopped; ui_card_text "$UI_MSG"
        fi
        ui_card_end
        tui_pause_enter
    else
        tui_first_line "$TUI_TMP/action.err"
        _tdrc2_reason=$TUI_FIRST_LINE
        if [ -z "$_tdrc2_reason" ]; then
            ui_t err_service; _tdrc2_reason=$UI_MSG
        fi
        ui_t act_try_again; _tdrc2_act=$UI_MSG
        tui_show_error_panel "$_tdrc2_reason" "$_tdrc2_act"
    fi
    TUI_SIGNAL=0
    return 0
}

tui_do_check() {
    tui_backend_capture "$TUI_TMP/check.out" "$TUI_TMP/check.err" check
    _tdck_rc=$?
    if [ "$_tdck_rc" = 130 ] || [ "$_tdck_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        ui_restore_terminal
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    tui_reload_or_die
    ui_restore_terminal
    ui_t check_title; _tdck_title=$UI_MSG
    printf '\n'
    ui_card_begin "$_tdck_title"
    ui_t result; _tdck_rlbl=$UI_MSG
    case "$_tdck_rc" in
        0)
            ui_t check_verified; ui_card_row "$_tdck_rlbl" "$UI_G_OK $UI_MSG" ok ;;
        1)
            ui_t check_waiting; ui_card_row "$_tdck_rlbl" "$UI_G_WARN_STATE $UI_MSG" warn ;;
        2)
            ui_t st_upstream_down; ui_card_row "$_tdck_rlbl" "$UI_G_FAIL $UI_MSG" error ;;
        3)
            ui_t check_failed; ui_card_row "$_tdck_rlbl" "$UI_G_FAIL $UI_MSG" error ;;
        4)
            ui_t check_connecting; ui_card_row "$_tdck_rlbl" "$UI_G_CONNECTING $UI_MSG" warn ;;
        75)
            ui_t check_busy; ui_card_row "$_tdck_rlbl" "$UI_G_WARN $UI_MSG" warn ;;
        *)
            ui_t check_failed; ui_card_row "$_tdck_rlbl" "$UI_G_FAIL $UI_MSG" error ;;
    esac
    tui_status_display
    ui_t state; ui_card_row "$UI_MSG" "$TS_STATE"
    if [ "$_tdck_rc" = 0 ] && tui_tunnel_fresh_verified; then
        ui_t exit_ip; ui_card_row "$UI_MSG" "$TS_EXIT_IP"
        tui_region_display
        ui_t region; ui_card_row "$UI_MSG" "$TUI_VAL"
    else
        tui_human_error
        if [ "$_tdck_rc" != 4 ] && [ "$_tdck_rc" != 0 ]; then
            if [ "$_tdck_rc" = 75 ]; then
                ui_t act_try_again; _tdck_act=$UI_MSG
                ui_t action; ui_card_wrap "$UI_MSG" "$_tdck_act"
            else
                ui_t reason; ui_card_wrap "$UI_MSG" "$TUI_REASON"
                ui_t action; ui_card_wrap "$UI_MSG" "$TUI_ACTION"
            fi
        fi
    fi
    ui_t generation; ui_card_row "$UI_MSG" "$TS_GENERATION"
    if [ "$_tdck_rc" = 0 ] && tui_tunnel_fresh_verified && tui_is_uint "$TS_TUNNEL_AGE"; then
        ui_t checked; ui_tf age_ago "$TS_TUNNEL_AGE"
        ui_card_row "$UI_MSG" "$UI_MSG"
    fi
    ui_card_end
    tui_pause_enter
    TUI_SIGNAL=0
    return 0
}

tui_do_doctor() {
    tui_backend_capture "$TUI_TMP/doctor.out" "$TUI_TMP/doctor.err" doctor
    _tdd_rc=$?
    if [ "$_tdd_rc" = 130 ] || [ "$_tdd_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        ui_restore_terminal
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    ui_restore_terminal
    _tdd_ok=0
    _tdd_warn=0
    _tdd_fail=0
    if [ -r "$TUI_TMP/doctor.out" ]; then
        while IFS= read -r _tdd_line || [ -n "$_tdd_line" ]; do
            _tdd_line=${_tdd_line%"$TUI_CR"}
            case "$_tdd_line" in
                "OK  "*) _tdd_ok=$((_tdd_ok + 1)) ;;
                "WARN "*) _tdd_warn=$((_tdd_warn + 1)) ;;
                "FAIL "*) _tdd_fail=$((_tdd_fail + 1)) ;;
            esac
        done < "$TUI_TMP/doctor.out"
    fi
    ui_t doctor_title; _tdd_title=$UI_MSG
    ui_tf doctor_summary "$_tdd_ok" "$_tdd_warn" "$_tdd_fail"; _tdd_sum=$UI_MSG
    ui_t summary; _tdd_slbl=$UI_MSG
    ui_t verdict; _tdd_vlbl=$UI_MSG
    printf '\n'
    ui_card_begin "$_tdd_title"
    ui_card_row "$_tdd_slbl" "$_tdd_sum"
    if [ "$_tdd_fail" = 0 ]; then
        ui_t doctor_healthy; ui_card_row "$_tdd_vlbl" "$UI_G_OK $UI_MSG" ok
    else
        ui_t doctor_attention; ui_card_row "$_tdd_vlbl" "$UI_G_FAIL $UI_MSG" error
    fi
    ui_card_end
    printf '\n'
    if [ -s "$TUI_TMP/doctor.out" ]; then
        while IFS= read -r _tdd_line || [ -n "$_tdd_line" ]; do
            _tdd_line=${_tdd_line%"$TUI_CR"}
            case "$_tdd_line" in
                "OK  "*)
                    _tdd_rest=$(ui_sanitize "${_tdd_line#OK  }")
                    ui_t doctor_ok; _tdd_tag=$UI_MSG
                    if [ "$UI_COLOR" = 1 ]; then
                        printf '  %s%s%s  %s\n' "$UI_C_OK" "$_tdd_tag" "$UI_C_RESET" "$_tdd_rest"
                    else
                        printf '  %s    %s\n' "$_tdd_tag" "$_tdd_rest"
                    fi ;;
                "WARN "*)
                    _tdd_rest=$(ui_sanitize "${_tdd_line#WARN }")
                    ui_t doctor_warn; _tdd_tag=$UI_MSG
                    if [ "$UI_COLOR" = 1 ]; then
                        printf '  %s%s%s  %s\n' "$UI_C_WARN" "$_tdd_tag" "$UI_C_RESET" "$_tdd_rest"
                    else
                        printf '  %s  %s\n' "$_tdd_tag" "$_tdd_rest"
                    fi ;;
                "FAIL "*)
                    _tdd_rest=$(ui_sanitize "${_tdd_line#FAIL }")
                    ui_t doctor_fail; _tdd_tag=$UI_MSG
                    if [ "$UI_COLOR" = 1 ]; then
                        printf '  %s%s%s  %s\n' "$UI_C_ERROR" "$_tdd_tag" "$UI_C_RESET" "$_tdd_rest"
                    else
                        printf '  %s  %s\n' "$_tdd_tag" "$_tdd_rest"
                    fi ;;
                *)
                    [ -n "$_tdd_line" ] && printf '  %s\n' "$(ui_sanitize "$_tdd_line")" ;;
            esac
        done < "$TUI_TMP/doctor.out"
    else
        ui_t doctor_no_output; ui_message_info "$UI_MSG"
    fi
    if [ "$_tdd_rc" != 0 ] && [ -s "$TUI_TMP/doctor.err" ]; then
        printf '\n'
        tui_first_line "$TUI_TMP/doctor.err"
        ui_message_error "$TUI_FIRST_LINE"
    fi
    tui_pause_enter
    TUI_SIGNAL=0
    return 0
}

tui_do_report() {
    ui_restore_terminal
    ui_t report_title; _tdr_title=$UI_MSG
    printf '\n'
    ui_card_begin "$_tdr_title"
    tui_i18n_row output local_file_only
    tui_i18n_row privacy privacy_masked
    tui_i18n_row upload never
    ui_card_end
    _tdr_stamp=$(date +%Y%m%d-%H%M%S 2>/dev/null || printf 'report')
    _tdr_default="${PSIPHON_ROOT:-}/opt/var/lib/psiphon/reports/diagnostic-$_tdr_stamp.txt"
    printf '\n'
    ui_t report_path_prompt; ui_prompt_line "$UI_MSG [$_tdr_default]: "
    tui_read_line
    case "$TUI_READ_STATUS" in
        signal) tui_exit_now "$TUI_SIGNAL" ;;
        eof) return 0 ;;
    esac
    TUI_INPUT=${TUI_INPUT%"$TUI_CR"}
    tui_trim_input
    _tdr_path=$TUI_INPUT
    if [ -z "$_tdr_path" ]; then _tdr_path=$_tdr_default; fi
    if ! tui_input_safe "$_tdr_path"; then
        printf '\n'
        ui_t path_required; ui_message_error "$UI_MSG"
        tui_pause_enter
        return 0
    fi
    _tdr_force=0
    if [ -e "$_tdr_path" ]; then
        ui_t overwrite_confirm; ui_prompt_line "$UI_MSG"
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) return 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            y|Y|yes|YES|Yes) _tdr_force=1 ;;
            *) ui_t msg_cancelled; ui_message_warn "$UI_MSG"; tui_pause_enter; return 0 ;;
        esac
    fi
    if [ "$_tdr_force" = 1 ]; then
        tui_backend_capture "$TUI_TMP/action.out" "$TUI_TMP/action.err" report --output "$_tdr_path" --force
    else
        tui_backend_capture "$TUI_TMP/action.out" "$TUI_TMP/action.err" report --output "$_tdr_path"
    fi
    _tdr_rc=$?
    if [ "$_tdr_rc" = 130 ] || [ "$_tdr_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    printf '\n'
    if [ "$_tdr_rc" = 0 ]; then
        ui_tf report_saved "$_tdr_path"
        ui_message_ok "$UI_MSG"
        ui_t hint_not_uploaded; ui_message_info "$UI_MSG"
    else
        tui_first_line "$TUI_TMP/action.err"
        _tdr_reason=$TUI_FIRST_LINE
        if [ -z "$_tdr_reason" ]; then ui_t err_service; _tdr_reason=$UI_MSG; fi
        ui_message_error "$_tdr_reason"
    fi
    tui_pause_enter
    TUI_SIGNAL=0
    return 0
}

tui_do_export_format() {
    _tdef_fmt=$1
    ui_restore_terminal
    tui_backend_capture "$TUI_TMP/action.out" "$TUI_TMP/action.err" export "$_tdef_fmt"
    _tdef_rc=$?
    if [ "$_tdef_rc" = 130 ] || [ "$_tdef_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    printf '\n'
    if [ "$_tdef_rc" = 0 ]; then
        while IFS= read -r _tdef_line || [ -n "$_tdef_line" ]; do
            printf '%s\n' "$(ui_sanitize "$_tdef_line")"
        done < "$TUI_TMP/action.out"
    else
        tui_first_line "$TUI_TMP/action.err"
        _tdef_reason=$TUI_FIRST_LINE
        if [ -z "$_tdef_reason" ]; then
            case "$_tdef_fmt" in
                http) ui_t export_http_disabled; _tdef_reason=$UI_MSG ;;
                *) ui_t err_service; _tdef_reason=$UI_MSG ;;
            esac
        fi
        ui_message_error "$_tdef_reason"
    fi
    tui_pause_enter
    TUI_SIGNAL=0
    return 0
}

tui_do_export_save() {
    ui_restore_terminal
    printf '\n'
    ui_t prompt_select_format; _teds_msg=$UI_MSG
    ui_prompt_line "$_teds_msg (socks5|http|sing-box|xray|xray-legacy): "
    tui_read_line
    case "$TUI_READ_STATUS" in
        signal) tui_exit_now "$TUI_SIGNAL" ;;
        eof) return 0 ;;
    esac
    tui_trim_input
    _teds_fmt=$TUI_INPUT
    case "$_teds_fmt" in
        socks5|http|sing-box|xray|xray-legacy) ;;
        '') return 0 ;;
        *) ui_t msg_invalid_choice_prefix; ui_message_warn "$UI_MSG '$_teds_fmt'"; tui_pause_enter; return 0 ;;
    esac
    ui_t save_path; ui_prompt_line "$UI_MSG "
    tui_read_line
    case "$TUI_READ_STATUS" in
        signal) tui_exit_now "$TUI_SIGNAL" ;;
        eof) return 0 ;;
    esac
    TUI_INPUT=${TUI_INPUT%"$TUI_CR"}
    tui_trim_input
    _teds_path=$TUI_INPUT
    if [ -z "$_teds_path" ] || ! tui_input_safe "$_teds_path"; then
        ui_t path_required; ui_message_error "$UI_MSG"
        tui_pause_enter
        return 0
    fi
    if [ -e "$_teds_path" ]; then
        ui_t overwrite_confirm; ui_prompt_line "$UI_MSG"
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) return 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            y|Y|yes|YES|Yes) ;;
            *) ui_t msg_cancelled; ui_message_warn "$UI_MSG"; tui_pause_enter; return 0 ;;
        esac
    fi
    tui_backend_capture "$TUI_TMP/action.out" "$TUI_TMP/action.err" export "$_teds_fmt"
    _teds_rc=$?
    if [ "$_teds_rc" != 0 ]; then
        printf '\n'
        tui_first_line "$TUI_TMP/action.err"
        _teds_reason=$TUI_FIRST_LINE
        if [ -z "$_teds_reason" ]; then ui_t err_service; _teds_reason=$UI_MSG; fi
        ui_message_error "$_teds_reason"
        tui_pause_enter
        return 0
    fi
    if ( umask 077; cat "$TUI_TMP/action.out" > "$_teds_path" ) 2>/dev/null; then
        printf '\n'
        ui_tf saved_path "$_teds_path"; ui_message_ok "$UI_MSG"
    else
        printf '\n'
        ui_t file_save_failed; ui_message_error "$UI_MSG $_teds_path"
    fi
    tui_pause_enter
    TUI_SIGNAL=0
    return 0
}

tui_parse_update_json() {
    _tpuj_file=$1
    TUI_UPD_INSTALLED=""
    TUI_UPD_AVAILABLE=""
    TUI_UPD_HAS_UPDATE=""
    [ -r "$_tpuj_file" ] || return 1
    _tpuj_parsed=$(awk '
        function getstr(line, key,    pat, pos, rest) {
            pat = "\"" key "\"[[:space:]]*:[[:space:]]*\""
            pos = match(line, pat)
            if (pos == 0) return ""
            rest = substr(line, pos + RLENGTH)
            if (match(rest, /^[^"]*/)) return substr(rest, 1, RLENGTH)
            return ""
        }
        function getbool(line, key,    pat, pos, rest) {
            pat = "\"" key "\"[[:space:]]*:[[:space:]]*"
            pos = match(line, pat)
            if (pos == 0) return ""
            rest = substr(line, pos + RLENGTH)
            if (rest ~ /^true/) return "true"
            if (rest ~ /^false/) return "false"
            return ""
        }
        {
            if (inst == "") inst = getstr($0, "installed")
            if (avail == "") avail = getstr($0, "available")
            if (has == "") has = getbool($0, "update_available")
        }
        END {
            if (inst == "" || avail == "" || has == "") exit 1
            printf "%s\n%s\n%s\n", inst, avail, has
        }
    ' "$_tpuj_file") || return 1
    TUI_UPD_INSTALLED=$(printf '%s\n' "$_tpuj_parsed" | sed -n '1p')
    TUI_UPD_AVAILABLE=$(printf '%s\n' "$_tpuj_parsed" | sed -n '2p')
    TUI_UPD_HAS_UPDATE=$(printf '%s\n' "$_tpuj_parsed" | sed -n '3p')
    case "$TUI_UPD_INSTALLED" in ''|*[!0-9A-Za-z._-]*) return 1 ;; esac
    case "$TUI_UPD_AVAILABLE" in ''|*[!0-9A-Za-z._-]*) return 1 ;; esac
    case "$TUI_UPD_HAS_UPDATE" in true|false) ;; *) return 1 ;; esac
    return 0
}

tui_do_update_check() {
    ui_restore_terminal
    tui_backend_capture "$TUI_TMP/update.out" "$TUI_TMP/action.err" update --check --json
    _tduc_rc=$?
    if [ "$_tduc_rc" = 130 ] || [ "$_tduc_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    if [ "$_tduc_rc" != 0 ] || ! tui_parse_update_json "$TUI_TMP/update.out"; then
        TUI_LATEST_STATE=error
        tui_first_line "$TUI_TMP/action.err"
        _tduc_reason=$TUI_FIRST_LINE
        if [ -z "$_tduc_reason" ]; then _tduc_reason="backend error"; fi
        printf '\n'
        ui_t update_check_failed; ui_message_error "$UI_MSG $_tduc_reason"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    TUI_LATEST_INSTALLED=$TUI_UPD_INSTALLED
    TUI_LATEST_VERSION=$TUI_UPD_AVAILABLE
    if [ "$TUI_UPD_HAS_UPDATE" = true ]; then
        TUI_LATEST_STATE=available
    else
        TUI_LATEST_STATE=uptodate
    fi
    TUI_SIGNAL=0
    return 0
}

tui_do_install_update() {
    _tdiu_old=$TS_VERSION_INSTALLED
    if [ -z "$_tdiu_old" ]; then _tdiu_old=$TS_VERSION_PROJECT; fi
    _tdiu_new=$TUI_LATEST_VERSION
    if [ -z "$_tdiu_new" ]; then _tdiu_new="latest"; fi
    tui_run_stream "$TUI_BACKEND" update
    _tdiu_rc=$?
    if [ "$_tdiu_rc" = 130 ] || [ "$_tdiu_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        printf '\n'
        ui_t update_interrupted; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    printf '\n'
    if [ "$_tdiu_rc" = 0 ]; then
        ui_t update_complete; _tdiu_title=$UI_MSG
        ui_card_begin "$_tdiu_title"
        ui_tf update_complete "$_tdiu_old" "$_tdiu_new"
        ui_card_wrap "" "$UI_MSG"
        ui_card_end
        TUI_SIGNAL=0
        tui_exit_after_reload_prompt
    else
        ui_t update_check_failed; _tdiu_msg=$UI_MSG
        ui_message_error "$_tdiu_msg (rc $_tdiu_rc)"
        TUI_SIGNAL=0
        tui_pause_enter
    fi
    return 0
}

tui_do_rollback() {
    if [ "$TS_ROLLBACK_AVAILABLE" != 1 ] || [ -z "$TS_VERSION_PREVIOUS" ]; then
        ui_restore_terminal
        printf '\n'
        ui_t update_no_rollback; ui_message_warn "$UI_MSG"
        tui_pause_enter
        return 0
    fi
    _tdrb_from=$TS_VERSION_INSTALLED
    if [ -z "$_tdrb_from" ]; then _tdrb_from=$TS_VERSION_PROJECT; fi
    _tdrb_to=$TS_VERSION_PREVIOUS
    ui_restore_terminal
    ui_t update_rollback_title; _tdrb_title=$UI_MSG
    tui_version_label "$_tdrb_from"; _tdrb_fromv=$TUI_VERSION_TEXT
    tui_version_label "$_tdrb_to"; _tdrb_tov=$TUI_VERSION_TEXT
    printf '\n'
    ui_card_begin "$_tdrb_title"
    ui_t current_version; ui_card_row "$UI_MSG" "$_tdrb_fromv"
    ui_t target_version; ui_card_row "$UI_MSG" "$_tdrb_tov"
    tui_i18n_row service restart_if_running
    ui_card_end
    printf '\n'
    ui_tf rollback_confirm "$_tdrb_fromv" "$_tdrb_tov"
    printf '  %s\n' "$UI_MSG"
    ui_t prompt_confirm_yes; ui_prompt_line "$UI_MSG"
    tui_read_line
    case "$TUI_READ_STATUS" in
        signal) TUI_SIGNAL=0; return 0 ;;
        eof) return 0 ;;
    esac
    TUI_INPUT=${TUI_INPUT%"$TUI_CR"}
    tui_trim_input
    if [ "$TUI_INPUT" != yes ]; then
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        tui_pause_enter
        return 0
    fi
    tui_backend_capture "$TUI_TMP/rollback.out" "$TUI_TMP/rollback.err" rollback
    _tdrb_rc=$?
    if [ "$_tdrb_rc" = 130 ] || [ "$_tdrb_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    printf '\n'
    if [ "$_tdrb_rc" = 0 ]; then
        ui_tf rollback_done "$_tdrb_fromv" "$_tdrb_tov"
        ui_message_ok "$UI_MSG"
        TUI_SIGNAL=0
        tui_exit_after_reload_prompt
    else
        tui_first_line "$TUI_TMP/rollback.err"
        _tdrb_reason=$TUI_FIRST_LINE
        if [ -z "$_tdrb_reason" ]; then ui_t update_rollback_failed; _tdrb_reason=$UI_MSG; fi
        ui_tf rollback_failed "$_tdrb_reason"
        ui_message_error "$UI_MSG"
        tui_pause_enter
        return 0
    fi
}

tui_do_uninstall() {
    _tdun_keep=$1
    ui_restore_terminal
    printf '\n'
    if [ "$_tdun_keep" = 1 ]; then
        ui_t uninstall_confirm_keep; _tdun_q=$UI_MSG
        ui_t uninstall_removed_label; _tdun_rem=$UI_MSG
        ui_t uninstall_kept_label; _tdun_keep_lbl=$UI_MSG
        ui_t uninstall_keep_remove_short; _tdun_remtxt=$UI_MSG
        ui_t uninstall_keep_line1; _tdun_l1=$UI_MSG
        ui_t uninstall_keep_line2; _tdun_l2=$UI_MSG
        ui_t uninstall_title; _tdun_title=$UI_MSG
        ui_card_begin "$_tdun_title"
        ui_card_text "$_tdun_q"
        ui_card_wrap "$_tdun_rem" "$_tdun_remtxt"
        ui_card_row "$_tdun_keep_lbl" "$_tdun_l1"
        ui_card_wrap "" "$_tdun_l2"
        ui_card_end
    else
        ui_t uninstall_confirm_complete; _tdun_q=$UI_MSG
        ui_t uninstall_removed_label; _tdun_rem=$UI_MSG
        ui_t uninstall_keep_line1; _tdun_l1=$UI_MSG
        ui_t uninstall_keep_line2; _tdun_l2=$UI_MSG
        ui_t uninstall_title; _tdun_title=$UI_MSG
        ui_card_begin "$_tdun_title"
        ui_card_text "$_tdun_q"
        ui_card_wrap "$_tdun_rem" "$_tdun_l1, $_tdun_l2"
        ui_card_end
    fi
    printf '\n'
    ui_t prompt_confirm_yes; ui_prompt_line "$UI_MSG"
    tui_read_line
    case "$TUI_READ_STATUS" in
        signal) TUI_SIGNAL=0; return 0 ;;
        eof) return 0 ;;
    esac
    TUI_INPUT=${TUI_INPUT%"$TUI_CR"}
    tui_trim_input
    if [ "$TUI_INPUT" != yes ]; then
        ui_t uninstall_cancelled; ui_message_warn "$UI_MSG"
        tui_pause_enter
        return 0
    fi
    if [ "$_tdun_keep" = 1 ]; then
        tui_backend_capture "$TUI_TMP/un.out" "$TUI_TMP/un.err" uninstall --yes --keep-config
    else
        tui_backend_capture "$TUI_TMP/un.out" "$TUI_TMP/un.err" uninstall --yes
    fi
    _tdun_rc=$?
    if [ "$_tdun_rc" = 130 ] || [ "$_tdun_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    printf '\n'
    if [ "$_tdun_rc" = 0 ]; then
        if [ "$_tdun_keep" = 1 ]; then
            ui_t uninstall_done_keep; ui_message_ok "$UI_MSG"
        else
            ui_t uninstall_done_complete; ui_message_ok "$UI_MSG"
        fi
        TUI_SIGNAL=0
        tui_exit_now 0
    else
        tui_first_line "$TUI_TMP/un.err"
        _tdun_reason=$TUI_FIRST_LINE
        if [ -z "$_tdun_reason" ]; then ui_t uninstall_failed; _tdun_reason=$UI_MSG; fi
        ui_t uninstall_failed; ui_message_error "$UI_MSG $_tdun_reason"
        tui_pause_enter
        return 0
    fi
}

tui_do_config_set() {
    _tdcs_key=$1
    _tdcs_val=$2
    _tdcs_effect=${3:-none}
    tui_backend_capture "$TUI_TMP/set.out" "$TUI_TMP/set.err" config set "$_tdcs_key" "$_tdcs_val"
    _tdcs_rc=$?
    if [ "$_tdcs_rc" = 130 ] || [ "$_tdcs_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
        ui_restore_terminal
        printf '\n'
        ui_t msg_cancelled; ui_message_warn "$UI_MSG"
        TUI_SIGNAL=0
        tui_pause_enter
        return 0
    fi
    ui_restore_terminal
    printf '\n'
    if [ "$_tdcs_rc" = 0 ]; then
        tui_setting_label "$_tdcs_key"
        _tdcs_lbl=$TUI_SETTING_LABEL
        tui_format_setting_value "$_tdcs_key" "$_tdcs_val"
        _tdcs_disp=$TUI_SETTING_DISPLAY
        ui_tf key_set "$_tdcs_lbl" "$_tdcs_disp"
        ui_message_ok "$UI_MSG"
        tui_reload_or_die
        if [ "$_tdcs_effect" = restart-service ] && [ "$TS_SERVICE_RUNNING" = 1 ]; then
            printf '\n'
            ui_t prompt_restart_apply; ui_prompt_line "$UI_MSG"
            tui_read_line
            case "$TUI_READ_STATUS" in
                signal) tui_exit_now "$TUI_SIGNAL" ;;
                eof) ;;
                *)
                    tui_trim_input
                    case "$TUI_INPUT" in
                        y|Y|yes|YES|Yes)
                            tui_backend_capture "$TUI_TMP/restart.out" "$TUI_TMP/restart.err" restart
                            _tdcs_rrc=$?
                            if [ "$_tdcs_rrc" = 0 ]; then
                                ui_t restart_requested; ui_message_ok "$UI_MSG"
                                tui_reload_or_die
                            else
                                tui_first_line "$TUI_TMP/restart.err"
                                _tdcs_rerr=$TUI_FIRST_LINE
                                if [ -z "$_tdcs_rerr" ]; then ui_t restart_failed; _tdcs_rerr=$UI_MSG; fi
                                ui_message_error "$_tdcs_rerr"
                            fi ;;
                    esac ;;
            esac
        fi
        TUI_SIGNAL=0
        tui_pause_enter
    else
        tui_first_line "$TUI_TMP/set.err"
        _tdcs_reason=$TUI_FIRST_LINE
        if [ -z "$_tdcs_reason" ]; then ui_t err_service; _tdcs_reason=$UI_MSG; fi
        ui_t act_fix_value; _tdcs_act=$UI_MSG
        TUI_SIGNAL=0
        tui_show_error_panel "$_tdcs_reason" "$_tdcs_act"
    fi
    return 0
}

tui_do_edit_setting() {
    _tdes_row=$1
    _tdes_filter=$2
    tui_schema_select "$_tdes_filter" "$_tdes_row" || return 0
    _tdes_key=$D_KEY
    _tdes_val=$D_VALUE
    _tdes_def=$D_DEFAULT
    _tdes_allowed=$D_ALLOWED
    _tdes_effect=$D_EFFECT
    tui_setting_label "$_tdes_key"
    _tdes_label=$TUI_SETTING_LABEL
    while :; do
        ui_screen_enter
        ui_screen_clear
        _tdes_title="Edit $UI_G_DOT $_tdes_label"
        ui_card_begin "$_tdes_title"
        ui_t key; ui_card_row "$UI_MSG" "$_tdes_key"
        ui_t current; ui_card_row "$UI_MSG" "$_tdes_val"
        ui_t allowed; ui_card_row "$UI_MSG" "$_tdes_allowed"
        ui_t default; ui_card_row "$UI_MSG" "$_tdes_def"
        ui_t applies; _tdes_albl=$UI_MSG
        case "$_tdes_effect" in
            restart-service) ui_t effect_restart_service ;;
            watchdog-immediate) ui_t effect_watchdog_immediate ;;
            next-check) ui_t effect_next_check ;;
            next-rotation) ui_t effect_next_rotation ;;
            boot-only) ui_t effect_boot_only ;;
            none|*) ui_t effect_none ;;
        esac
        ui_card_row "$_tdes_albl" "$UI_MSG"
        if [ "$_tdes_key" = DENY_REGIONS ]; then
            ui_t hint_clear_deny_regions
            ui_card_text "$UI_MSG"
        fi
        ui_card_end
        printf '\n'
        tui_prompt_only prompt_new_value
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) return 0 ;;
        esac
        TUI_INPUT=${TUI_INPUT%"$TUI_CR"}
        tui_trim_input
        _tdes_new=$TUI_INPUT
        if [ -z "$_tdes_new" ]; then
            return 0
        fi
        if ! tui_input_safe "$_tdes_new"; then
            ui_t act_fix_value; TUI_ERROR=$UI_MSG
            continue
        fi
        _tdes_submit=$_tdes_new
        if [ "$_tdes_key" = DENY_REGIONS ]; then
            case "$_tdes_new" in
                [Cc][Ll][Ee][Aa][Rr]|none|NONE|None|-) _tdes_submit="" ;;
            esac
        fi
        # Explicit warning for enabling periodic watchdog speed tests.
        if [ "$_tdes_key" = BULK_TEST_MB ] && [ "$_tdes_new" != 0 ] && [ "$_tdes_val" = 0 ]; then
            ui_restore_terminal
            printf '\n'
            ui_t bulk_test_warning; ui_message_warn "$UI_MSG"
            ui_t prompt_continue_yn; ui_prompt_line "$UI_MSG"
            tui_read_line
            case "$TUI_READ_STATUS" in
                signal) tui_exit_now "$TUI_SIGNAL" ;;
                eof) return 0 ;;
            esac
            tui_trim_input
            case "$TUI_INPUT" in
                y|Y|yes|YES|Yes) ;;
                *) return 0 ;;
            esac
        fi
        tui_do_config_set "$_tdes_key" "$_tdes_submit" "$_tdes_effect"
        return 0
    done
}

# ---------------------------------------------------------------------------
# Interactive menus
# ---------------------------------------------------------------------------

tui_shown_screen() {
    _tss_kind=$1
    ui_screen_enter
    ui_screen_clear
    case "$_tss_kind" in
        main) tui_draw_main ;;
        connection) tui_draw_connection ;;
        region) tui_draw_region ;;
        settings) tui_draw_settings ;;
        proxy) tui_draw_proxy_settings ;;
        watchdog) tui_draw_watchdog_settings ;;
        memory) tui_draw_memory_settings ;;
        autostart) tui_draw_autostart ;;
        export) tui_draw_export ;;
        diagnostics) tui_draw_diagnostics ;;
        speedtest) tui_draw_speedtest_size ;;
        logs) tui_draw_logs ;;
        update) tui_draw_update ;;
        uninstall) tui_draw_uninstall ;;
    esac
}

tui_menu_connection() {
    while :; do
        TUI_SIGNAL=0
        tui_shown_screen connection
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1)
                if [ "$TS_SERVICE_RUNNING" = 1 ]; then
                    tui_do_start_stop stop
                else
                    tui_do_start_stop start
                fi
                tui_reload_or_die ;;
            2) tui_do_reconnect; tui_reload_or_die ;;
            3) tui_menu_region ;;
            b|B) return 0 ;;
            r|R) tui_reload_or_die ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_menu_region() {
    while :; do
        TUI_SIGNAL=0
        tui_reload_or_die
        tui_load_regions
        tui_shown_screen region
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1) tui_do_region_change auto ;;
            c|C)
                ui_restore_terminal
                printf '\n'
                ui_t region_enter_code; _tmr_msg=$UI_MSG
                ui_prompt_line "$_tmr_msg (two letters): "
                tui_read_line
                case "$TUI_READ_STATUS" in
                    signal) tui_exit_now "$TUI_SIGNAL" ;;
                    eof) continue ;;
                esac
                TUI_INPUT=${TUI_INPUT%"$TUI_CR"}
                tui_trim_input
                _tmr_code=$TUI_INPUT
                case "$_tmr_code" in
                    [A-Za-z][A-Za-z]) ;;
                    *) if [ -n "$_tmr_code" ]; then tui_invalid_choice "$_tmr_code"; fi; continue ;;
                esac
                _tmr_code=$(printf '%s' "$_tmr_code" | LC_ALL=C tr 'abcdefghijklmnopqrstuvwxyz' 'ABCDEFGHIJKLMNOPQRSTUVWXYZ')
                if [ "$TUI_R_VALID" = 1 ]; then
                    case " $TUI_R_REGIONS " in
                        *" $_tmr_code "*) ;;
                        *)
                            ui_tf unconfirmed_region "$_tmr_code"; _tmr_warn=$UI_MSG
                            ui_t msg_availability_not_guaranteed; _tmr_warn2=$UI_MSG
                            ui_message_warn "$_tmr_warn $_tmr_warn2"
                            ui_t prompt_continue_yn; ui_prompt_line "$UI_MSG"
                            tui_read_line
                            case "$TUI_READ_STATUS" in
                                signal) tui_exit_now "$TUI_SIGNAL" ;;
                                eof) continue ;;
                            esac
                            tui_trim_input
                            case "$TUI_INPUT" in
                                y|Y|yes|YES|Yes) ;;
                                *) continue ;;
                            esac ;;
                    esac
                else
                    ui_tf unconfirmed_region "$_tmr_code"; _tmr_warn=$UI_MSG
                    ui_t msg_availability_not_guaranteed; _tmr_warn2=$UI_MSG
                    ui_message_warn "$_tmr_warn $_tmr_warn2"
                    ui_t prompt_continue_yn; ui_prompt_line "$UI_MSG"
                    tui_read_line
                    case "$TUI_READ_STATUS" in
                        signal) tui_exit_now "$TUI_SIGNAL" ;;
                        eof) continue ;;
                    esac
                    tui_trim_input
                    case "$TUI_INPUT" in
                        y|Y|yes|YES|Yes) ;;
                        *) continue ;;
                    esac
                fi
                tui_do_region_change "$_tmr_code" ;;
            b|B) return 0 ;;
            r|R) ;;
            '')
                ;;
            *)
                if [ "$TUI_R_VALID" = 1 ] && tui_is_uint "$TUI_INPUT" && [ "$TUI_INPUT" -ge 2 ] 2>/dev/null; then
                    _tmr_idx=$((TUI_INPUT - 1))
                    _tmr_sel=""
                    _tmr_i=0
                    _tmr_rest="$TUI_R_REGIONS"
                    while [ -n "$_tmr_rest" ]; do
                        _tmr_c=${_tmr_rest%% *}
                        if [ "$_tmr_rest" = "$_tmr_c" ]; then _tmr_rest=""; else _tmr_rest=${_tmr_rest#* }; fi
                        _tmr_i=$((_tmr_i + 1))
                        if [ "$_tmr_i" = "$_tmr_idx" ]; then _tmr_sel=$_tmr_c; break; fi
                    done
                    if [ -n "$_tmr_sel" ]; then
                        tui_do_region_change "$_tmr_sel"
                    else
                        tui_invalid_choice "$TUI_INPUT"
                    fi
                else
                    tui_invalid_choice "$TUI_INPUT"
                fi ;;
        esac
    done
}

tui_settings_list_loop() {
    _tsll_filter=$1
    _tsll_kind=$2
    while :; do
        TUI_SIGNAL=0
        if ! tui_schema_load; then
            ui_restore_terminal
            printf '\n'
            tui_show_backend_failure "$TUI_TMP/schema.err" act_run_diag
            return 0
        fi
        tui_shown_screen "$_tsll_kind"
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            b|B) return 0 ;;
            r|R) ;;
            '')
                ;;
            *)
                if tui_is_uint "$TUI_INPUT" && [ "$TUI_INPUT" -ge 1 ] 2>/dev/null; then
                    if ! tui_schema_select "$_tsll_filter" "$TUI_INPUT"; then
                        tui_invalid_choice "$TUI_INPUT"
                        continue
                    fi
                    if [ "$D_EDITABLE" = 0 ]; then
                        TUI_ERROR="Setting is read-only in the menu"
                        continue
                    fi
                    tui_do_edit_setting "$TUI_INPUT" "$_tsll_filter"
                    if [ "$_tsll_kind" = proxy ] || [ "$_tsll_kind" = memory ]; then
                        : # fall through to schema reload on next iteration
                    fi
                    tui_reload_or_die
                else
                    tui_invalid_choice "$TUI_INPUT"
                fi ;;
        esac
    done
}

tui_menu_autostart() {
    while :; do
        TUI_SIGNAL=0
        tui_reload_or_die
        tui_shown_screen autostart
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1)
                if [ "$TS_AUTOSTART_ENABLED" = 1 ]; then _tma_act=off; else _tma_act=on; fi
                tui_backend_capture "$TUI_TMP/action.out" "$TUI_TMP/action.err" autostart "$_tma_act"
                _tma_rc=$?
                ui_restore_terminal
                printf '\n'
                if [ "$_tma_rc" = 0 ]; then
                    ui_t msg_saved; ui_message_ok "$UI_MSG"
                    tui_reload_or_die
                    TUI_SIGNAL=0
                    tui_pause_enter
                else
                    tui_first_line "$TUI_TMP/action.err"
                    _tma_r=$TUI_FIRST_LINE
                    if [ -z "$_tma_r" ]; then ui_t err_service; _tma_r=$UI_MSG; fi
                    ui_t act_try_again; _tma_a=$UI_MSG
                    TUI_SIGNAL=0
                    tui_show_error_panel "$_tma_r" "$_tma_a"
                fi ;;
            b|B) return 0 ;;
            r|R) ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_menu_export() {
    while :; do
        TUI_SIGNAL=0
        tui_shown_screen export
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1) tui_do_export_format socks5 ;;
            2)
                if [ "$TS_HTTP_ENABLED" = 1 ]; then
                    tui_do_export_format http
                else
                    ui_restore_terminal
                    printf '\n'
                    ui_t export_http_disabled; ui_message_warn "$UI_MSG"
                    tui_pause_enter
                fi ;;
            3) tui_do_export_format sing-box ;;
            4) tui_do_export_format xray ;;
            5) tui_do_export_save ;;
            b|B) return 0 ;;
            r|R) ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_menu_ndm() {
    while :; do
        TUI_SIGNAL=0
        ui_screen_enter
        ui_screen_clear
        ui_t title_ndm; ui_card_begin "$UI_MSG"
        tui_backend_capture "$TUI_TMP/ndm.out" "$TUI_TMP/ndm.err" ndm status
        _tmn_if="none"
        _tmn_cap="0"
        _tmn_os="unknown"
        if [ -r "$TUI_TMP/ndm.out" ]; then
            while IFS= read -r _tmn_l || [ -n "$_tmn_l" ]; do
                case "$_tmn_l" in
                    interface=*) _tmn_if=${_tmn_l#interface=} ;;
                    capable=*) _tmn_cap=${_tmn_l#capable=} ;;
                    os_version=*) _tmn_os=${_tmn_l#os_version=} ;;
                esac
            done < "$TUI_TMP/ndm.out"
        fi
        ui_card_row "KeeneticOS" "$(ui_sanitize "$_tmn_os")"
        ui_card_row "Proxy" "$(ui_sanitize "$_tmn_if")"
        ui_card_row "Capable" "$([ "$_tmn_cap" = 1 ] && printf yes || printf no)"
        ui_card_end
        printf '\n'
        ui_t ndm_setup; ui_menu_item 1 "$UI_MSG"
        ui_t ndm_remove; ui_menu_item 2 "$UI_MSG"
        ui_t settings_back; ui_menu_item b "$UI_MSG"
        printf '\n'
        tui_prompt_only prompt_select_action
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1|2)
                _tmn_choice=$TUI_INPUT
                if [ "$_tmn_choice" = 1 ]; then
                    ui_t ndm_setup
                else
                    ui_t ndm_remove
                fi
                printf '\n%s [%s]\n' "$UI_MSG" "${TS_INSTANCE:-default}"
                ui_t prompt_confirm_yes; ui_prompt_line "$UI_MSG"
                tui_read_line
                case "$TUI_READ_STATUS" in
                    signal) tui_exit_now "$TUI_SIGNAL" ;;
                    eof) tui_exit_now 0 ;;
                esac
                TUI_INPUT=${TUI_INPUT%"$TUI_CR"}
                tui_trim_input
                if [ "$TUI_INPUT" != yes ]; then
                    continue
                fi
                TUI_INPUT=$_tmn_choice
                ;;
        esac
        case "$TUI_INPUT" in
            1)
                tui_backend_capture "$TUI_TMP/ndm.act" "$TUI_TMP/ndm.aerr" ndm setup --yes
                _tmn_rc=$?
                ui_restore_terminal
                printf '\n'
                if [ "$_tmn_rc" = 0 ]; then
                    ui_t msg_saved; ui_message_ok "$UI_MSG"
                else
                    tui_first_line "$TUI_TMP/ndm.aerr"
                    ui_message_error "${TUI_FIRST_LINE:-ndm setup failed}"
                fi
                tui_pause_enter ;;
            2)
                tui_backend_capture "$TUI_TMP/ndm.act" "$TUI_TMP/ndm.aerr" ndm remove --yes
                _tmn_rc=$?
                ui_restore_terminal
                printf '\n'
                if [ "$_tmn_rc" = 0 ]; then
                    ui_t msg_saved; ui_message_ok "$UI_MSG"
                else
                    tui_first_line "$TUI_TMP/ndm.aerr"
                    ui_message_error "${TUI_FIRST_LINE:-ndm remove failed}"
                fi
                tui_pause_enter ;;
            b|B) return 0 ;;
            r|R|'') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_menu_settings() {
    while :; do
        TUI_SIGNAL=0
        tui_shown_screen settings
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1) tui_settings_list_loop "SOCKS_PORT HTTP_ENABLED HTTP_PORT SSH_CHANNEL_WINDOW TUNNEL_POOL_SIZE PROTOCOL_POLICY DISABLE_TACTICS DPI_PROTECTION" proxy ;;
            2) tui_settings_list_loop "WATCHDOG_ENABLED WATCHDOG_MODE WATCHDOG_PROFILE POOL_PROBE_SAMPLES CHECK_INTERVAL_SEC RETRY_INTERVAL_SEC STARTUP_GRACE_SEC DENY_REGIONS FAIL_THRESHOLD BULK_TEST_MB MIN_THROUGHPUT_KBPS GOOGLE_CHECK_INTERVAL_SEC ROTATE_TIMEOUT_SEC TUNNEL_READY_TIMEOUT_SEC POST_ROTATE_POLL_SEC MAX_ROTATIONS_PER_HOUR LOG_MAX_KB LOG_KEEP_KB" watchdog ;;
            3) tui_settings_list_loop "GOMEMLIMIT" memory ;;
            4) tui_menu_autostart ;;
            5) tui_menu_export ;;
            6)
                if [ "${TS_NDM_CAPABLE:-0}" = 1 ]; then
                    tui_menu_ndm
                else
                    tui_invalid_choice "$TUI_INPUT"
                fi ;;
            b|B) return 0 ;;
            r|R) ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_menu_diagnostics() {
    while :; do
        TUI_SIGNAL=0
        tui_shown_screen diagnostics
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1) tui_do_check; tui_reload_or_die ;;
            2) tui_menu_speedtest ;;
            3) tui_menu_logs ;;
            4) tui_do_doctor; tui_reload_or_die ;;
            5) tui_do_report; tui_reload_or_die ;;
            b|B) return 0 ;;
            r|R) tui_reload_or_die ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_menu_speedtest() {
    while :; do
        TUI_SIGNAL=0
        tui_shown_screen speedtest
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1|2|3)
                if [ "$TS_STATE" != CONNECTED ] || ! tui_tunnel_fresh_verified || [ "$TS_LISTENER_STATE" != loopback ]; then
                    ui_restore_terminal
                    printf '\n'
                    ui_t speedtest_title; _tms_title=$UI_MSG
                    ui_t speedtest_requires; _tms_msg=$UI_MSG
                    ui_t speedtest_check_action; _tms_act=$UI_MSG
                    ui_t status; _tms_stlbl=$UI_MSG
                    tui_status_display; _tms_sval=$TUI_VAL; _tms_sstyle=$TUI_VSTYLE
                    ui_card_begin "$_tms_title"
                    ui_card_row "$_tms_stlbl" "$_tms_sval" "$_tms_sstyle"
                    ui_card_text "$_tms_msg"
                    ui_card_end
                    printf '\n'
                    ui_message_warn "$_tms_act"
                    tui_pause_enter
                    return 0
                fi
                case "$TUI_INPUT" in
                    1) _tms_size=1 ;;
                    2) _tms_size=5 ;;
                    3) _tms_size=10 ;;
                esac
                tui_run_stream "$TUI_BACKEND" speedtest --size "$_tms_size"
                _tms_rc=$?
                if [ "$_tms_rc" = 130 ] || [ "$_tms_rc" = 143 ] || [ "$TUI_SIGNAL" != 0 ]; then
                    printf '\n'
                    ui_t speedtest_cancelled; ui_message_warn "$UI_MSG"
                    TUI_SIGNAL=0
                    return 0
                fi
                if [ "$_tms_rc" = 0 ]; then
                    tui_pause_enter
                else
                    printf '\n'
                    ui_t speedtest_failed; _tms_fail=$UI_MSG
                    ui_message_error "$_tms_fail (rc $_tms_rc)"
                    TUI_SIGNAL=0
                    tui_pause_enter
                fi
                return 0 ;;
            b|B) return 0 ;;
            r|R) ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_menu_logs() {
    while :; do
        TUI_SIGNAL=0
        tui_shown_screen logs
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1|2)
                if [ "$TUI_INPUT" = 1 ]; then _tml_src=client; else _tml_src=supervisor; fi
                ui_restore_terminal
                printf '\n Logs %s %s.log %s live\n' "$UI_G_DOT" "$_tml_src" "$UI_G_DOT"
                ui_t hint_live_logs; printf '  %s%s%s\n\n' "$UI_C_DIM" "$UI_MSG" "$UI_C_RESET"
                tui_run_stream "$TUI_BACKEND" logs --follow "$_tml_src"
                _tml_rc=$?
                TUI_SIGNAL=0
                if [ "$_tml_rc" != 0 ] && [ "$_tml_rc" != 130 ] && [ "$_tml_rc" != 143 ]; then
                    ui_restore_terminal
                    printf '\n'
                    ui_t err_service; _tml_e=$UI_MSG
                    ui_message_error "$_tml_e (rc $_tml_rc)"
                    tui_pause_enter
                fi ;;
            3)
                ui_restore_terminal
                printf '\n Logs %s watchdog.log %s live\n' "$UI_G_DOT" "$UI_G_DOT"
                ui_t hint_live_logs; printf '  %s%s%s\n\n' "$UI_C_DIM" "$UI_MSG" "$UI_C_RESET"
                tui_run_stream "$TUI_BACKEND" logs --follow watchdog
                _tml_rc=$?
                TUI_SIGNAL=0
                if [ "$_tml_rc" != 0 ] && [ "$_tml_rc" != 130 ] && [ "$_tml_rc" != 143 ]; then
                    ui_restore_terminal
                    printf '\n'
                    ui_t err_service; _tml_e=$UI_MSG
                    ui_message_error "$_tml_e (rc $_tml_rc)"
                    tui_pause_enter
                fi ;;
            b|B) return 0 ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_menu_update() {
    while :; do
        TUI_SIGNAL=0
        tui_shown_screen update
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1) tui_do_update_check ;;
            2) tui_do_install_update ;;
            3) tui_do_rollback ;;
            b|B) return 0 ;;
            r|R) tui_reload_or_die ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_menu_uninstall() {
    while :; do
        TUI_SIGNAL=0
        tui_shown_screen uninstall
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1) tui_do_uninstall 1 ;;
            2) tui_do_uninstall 0 ;;
            b|B) return 0 ;;
            r|R) ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_loop_main() {
    while :; do
        TUI_SIGNAL=0
        tui_shown_screen main
        tui_read_line
        case "$TUI_READ_STATUS" in
            signal) tui_exit_now "$TUI_SIGNAL" ;;
            eof) tui_exit_now 0 ;;
        esac
        tui_trim_input
        case "$TUI_INPUT" in
            1) tui_menu_connection; tui_reload_or_die ;;
            2) tui_menu_settings; tui_reload_or_die ;;
            3) tui_menu_diagnostics; tui_reload_or_die ;;
            4) tui_menu_update; tui_reload_or_die ;;
            5) tui_menu_uninstall; tui_reload_or_die ;;
            0|q|Q) tui_exit_now 0 ;;
            r|R) tui_reload_or_die ;;
            '') ;;
            *) tui_invalid_choice "$TUI_INPUT" ;;
        esac
    done
}

tui_main() {
    if ! ( : < /dev/tty > /dev/tty ) 2>/dev/null; then
        printf 'psiphon: menu requires an interactive terminal\n' >&2
        return 2
    fi
    if [ "${UI_INITIALIZED:-0}" != 1 ]; then
        ui_init
    fi
    TUI_BACKEND=${PSIPHON_TUI_BACKEND:-${PSIPHON_SELF:-psiphon}}
    TUI_SIGNAL=0
    TUI_ACTION_PID=""
    TUI_CLEANUP_DONE=0
    TUI_TTY_OPEN=0
    TUI_TMP="${TMPDIR:-/tmp}/psiphon-tui.$$"
    if [ -e "$TUI_TMP" ]; then
        rm -rf "$TUI_TMP" 2>/dev/null || true
    fi
    (umask 077; mkdir -p "$TUI_TMP") || {
        printf 'psiphon: cannot create temporary directory\n' >&2
        return 2
    }
    chmod 700 "$TUI_TMP" 2>/dev/null || true
    exec 3</dev/tty || {
        rm -rf "$TUI_TMP" 2>/dev/null || true
        printf 'psiphon: menu requires an interactive terminal\n' >&2
        return 2
    }
    TUI_TTY_OPEN=1
    trap 'tui_signal 130' INT
    trap 'tui_signal 143' TERM
    trap 'tui_signal 129' HUP
    trap 'tui_cleanup' 0
    if ! tui_load_status; then
        ui_restore_terminal
        printf '\n'
        ui_message_error "$TUI_LOAD_ERR"
        ui_t msg_retry_hint
        printf '  %s\n' "$UI_MSG"
        tui_cleanup
        return 1
    fi
    TUI_LATEST_STATE=unchecked
    TUI_LATEST_INSTALLED=""
    TUI_LATEST_VERSION=""
    TUI_LATEST_ERROR=""
    TUI_RUNNING=1
    tui_loop_main
    tui_cleanup
    return 0
}
