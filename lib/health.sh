#!/bin/sh
# shellcheck disable=SC2034
# Canonical helper-backed local service readiness check.
#
# The RFC 1928 method negotiation lives ONLY in cmd/psiphon-probe
# (--mode socks5 / ops=socks5-check-v1). Shell callers validate the helper
# binary/version, enforce an outer watchdog (no timeout/nc/od/dd dependency),
# and parse its structured key=value diagnostics. Missing or incompatible
# helpers fail closed; they never count as a successful health check.
#
# Expected caller globals (optional): HEALTH_TMP_DIR, PSIPHON_PROBE_BIN.

HEALTH_PROBE_CAPABILITY="socks5-check-v1"
HEALTH_PROBE_VERIFIED=""
HEALTH_PROBE_BIN=""
HEALTH_PROBE_ERROR=""
HEALTH_SOCKS_VERDICT=""
HEALTH_SOCKS_DETAIL=""
HEALTH_SOCKS_STAGE=""
HEALTH_SOCKS_REASON=""
HEALTH_SOCKS_DURATION_MS=""

# Bounded --version probe: a damaged/hanging helper must not block readiness.
health_probe_version() {
    _hpv_path=$1
    _hpv_dir=${HEALTH_TMP_DIR:-${TMPBASE:-${TMPDIR:-/tmp}}}
    if [ ! -d "$_hpv_dir" ]; then
        mkdir -p "$_hpv_dir" 2>/dev/null || _hpv_dir=${TMPDIR:-/tmp}
    fi
    if ! _hpv_tmp="$(umask 077; mktemp "$_hpv_dir/psiphon-probe-ver.XXXXXX" 2>/dev/null)"; then
        return 1
    fi
    "$_hpv_path" --version > "$_hpv_tmp" 2>&1 &
    _hpv_pid=$!
    (
        sleep 3 &
        _hpv_sleep=$!
        trap 'kill "$_hpv_sleep" 2>/dev/null || true; exit 0' TERM INT HUP
        wait "$_hpv_sleep" 2>/dev/null || exit 0
        : > "${_hpv_tmp}.timeout" 2>/dev/null || true
        kill -TERM "$_hpv_pid" 2>/dev/null || true
        sleep 1 &
        _hpv_sleep=$!
        wait "$_hpv_sleep" 2>/dev/null || exit 0
        kill -KILL "$_hpv_pid" 2>/dev/null || true
        exit 0
    ) &
    _hpv_watch=$!
    _hpv_rc=0
    wait "$_hpv_pid" 2>/dev/null || _hpv_rc=$?
    kill -TERM "$_hpv_watch" 2>/dev/null || true
    wait "$_hpv_watch" 2>/dev/null || true
    if [ -e "${_hpv_tmp}.timeout" ]; then
        _hpv_rc=124
    fi
    _hpv_line=""
    if [ -r "$_hpv_tmp" ]; then
        IFS= read -r _hpv_line < "$_hpv_tmp" || _hpv_line=""
    fi
    rm -f "$_hpv_tmp" "${_hpv_tmp}.timeout" 2>/dev/null || true
    if [ -n "$_hpv_line" ]; then
        printf '%s\n' "$_hpv_line"
    fi
    return "$_hpv_rc"
}

health_probe_supports_socks5() {
    _hps_path=${1:-}
    [ -n "$_hps_path" ] || return 1
    [ -f "$_hps_path" ] && [ -x "$_hps_path" ] || return 1
    if [ "$HEALTH_PROBE_VERIFIED" = "$_hps_path" ]; then
        return 0
    fi
    _hps_out="$(health_probe_version "$_hps_path")" || _hps_out=""
    case "$_hps_out" in
        *"ops=${HEALTH_PROBE_CAPABILITY}"*)
            HEALTH_PROBE_VERIFIED="$_hps_path"
            return 0
            ;;
    esac
    return 1
}

# health_probe_find [candidate ...]
# Selects the first existing, executable, and socks5-check-v1 capable helper.
health_probe_find() {
    HEALTH_PROBE_BIN=""
    HEALTH_PROBE_ERROR=""
    for _hpf_c in "$@"; do
        [ -n "$_hpf_c" ] || continue
        if [ ! -e "$_hpf_c" ] && [ ! -L "$_hpf_c" ]; then
            continue
        fi
        if [ ! -f "$_hpf_c" ] || [ ! -x "$_hpf_c" ]; then
            HEALTH_PROBE_ERROR="helper-invalid"
            continue
        fi
        if health_probe_supports_socks5 "$_hpf_c"; then
            HEALTH_PROBE_BIN="$_hpf_c"
            HEALTH_PROBE_ERROR=""
            return 0
        fi
        HEALTH_PROBE_ERROR="helper-incompatible"
    done
    [ -n "$HEALTH_PROBE_ERROR" ] || HEALTH_PROBE_ERROR="helper-missing"
    return 1
}

health_probe_sanitize_detail() {
    _hpsd_raw=${1:-}
    printf '%s' "$_hpsd_raw" | tr -cd 'A-Za-z0-9._:-' | cut -c1-80
}

# health_socks5_check HELPER_PATH PORT [TIMEOUT_SEC]
# Returns 0 only for a verified RFC 1928 reply (VER=5, METHOD=00 no-auth).
# Returns 2 for a missing/incompatible helper or local invocation failure.
health_socks5_check() {
    _hsc_helper=${1:-}
    _hsc_port=${2:-}
    _hsc_timeout=${3:-2}
    HEALTH_SOCKS_VERDICT=""
    HEALTH_SOCKS_DETAIL=""
    HEALTH_SOCKS_STAGE=""
    HEALTH_SOCKS_REASON=""
    HEALTH_SOCKS_DURATION_MS=""

    case "$_hsc_port" in
        ''|*[!0-9]*|0*) _hsc_port_valid=0 ;;
        *) _hsc_port_valid=1 ;;
    esac
    if [ "$_hsc_port_valid" = 1 ]; then
        [ "$_hsc_port" -ge 1 ] 2>/dev/null && [ "$_hsc_port" -le 65535 ] 2>/dev/null || _hsc_port_valid=0
    fi
    if [ "$_hsc_port_valid" != 1 ]; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="invalid-socks-port"
        HEALTH_SOCKS_STAGE="config"
        HEALTH_SOCKS_REASON="invalid-port"
        return 2
    fi

    case "$_hsc_timeout" in
        ''|*[!0-9]*|0*) _hsc_timeout=2 ;;
    esac
    [ "$_hsc_timeout" -le 30 ] 2>/dev/null || _hsc_timeout=30

    if [ -z "$_hsc_helper" ] || { [ ! -e "$_hsc_helper" ] && [ ! -L "$_hsc_helper" ]; }; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="socks5-helper-missing"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="helper-missing"
        return 2
    fi
    if [ ! -f "$_hsc_helper" ] || [ ! -x "$_hsc_helper" ]; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="socks5-helper-invalid"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="helper-invalid"
        return 2
    fi
    if ! health_probe_supports_socks5 "$_hsc_helper"; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="socks5-helper-incompatible"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="helper-incompatible"
        return 2
    fi

    _hsc_dir=${HEALTH_TMP_DIR:-${TMPBASE:-${TMPDIR:-/tmp}}}
    if [ ! -d "$_hsc_dir" ]; then
        mkdir -p "$_hsc_dir" 2>/dev/null || _hsc_dir=${TMPDIR:-/tmp}
    fi
    if ! _hsc_out_tmp="$(umask 077; mktemp "$_hsc_dir/psiphon-health.XXXXXX" 2>/dev/null)"; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="socks5-helper-temp-failed"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="temp-failed"
        return 2
    fi

    "$_hsc_helper" --mode socks5 --socks "127.0.0.1:$_hsc_port" --timeout "$_hsc_timeout" --kv \
        > "$_hsc_out_tmp" 2>&1 &
    _hsc_pid=$!
    _hsc_waited=0
    _hsc_limit=$((_hsc_timeout + 2))
    while kill -0 "$_hsc_pid" 2>/dev/null && [ "$_hsc_waited" -lt "$_hsc_limit" ]; do
        sleep 1 &
        wait $! 2>/dev/null || true
        _hsc_waited=$((_hsc_waited + 1))
    done
    _hsc_line=""
    if kill -0 "$_hsc_pid" 2>/dev/null; then
        kill -TERM "$_hsc_pid" 2>/dev/null || true
        sleep 1 &
        wait $! 2>/dev/null || true
        kill -KILL "$_hsc_pid" 2>/dev/null || true
        wait "$_hsc_pid" 2>/dev/null || true
        _hsc_rc=124
        _hsc_outer_timeout=1
    else
        wait "$_hsc_pid" 2>/dev/null
        _hsc_rc=$?
        _hsc_outer_timeout=0
        if [ -r "$_hsc_out_tmp" ]; then
            IFS= read -r _hsc_line < "$_hsc_out_tmp" || _hsc_line=""
        fi
    fi
    rm -f "$_hsc_out_tmp" 2>/dev/null || true

    _hsc_verdict=""
    _hsc_detail=""
    _hsc_stage=""
    _hsc_reason=""
    _hsc_duration=""
    for _hsc_tok in $_hsc_line; do
        case "$_hsc_tok" in
            verdict=*) _hsc_verdict=${_hsc_tok#verdict=} ;;
            detail=*) _hsc_detail=${_hsc_tok#detail=} ;;
            stage=*) _hsc_stage=${_hsc_tok#stage=} ;;
            reason=*) _hsc_reason=${_hsc_tok#reason=} ;;
            duration_ms=*) _hsc_duration=${_hsc_tok#duration_ms=} ;;
            *) ;;
        esac
    done
    _hsc_detail="$(health_probe_sanitize_detail "$_hsc_detail")"
    _hsc_stage="$(health_probe_sanitize_detail "$_hsc_stage")"
    _hsc_reason="$(health_probe_sanitize_detail "$_hsc_reason")"
    case "$_hsc_duration" in ''|*[!0-9]*) _hsc_duration="" ;; esac

    if [ "$_hsc_outer_timeout" = 1 ]; then
        HEALTH_SOCKS_VERDICT="inconclusive"
        HEALTH_SOCKS_DETAIL="socks5-timeout"
        HEALTH_SOCKS_STAGE="timeout"
        HEALTH_SOCKS_REASON="deadline-exceeded"
        return 1
    fi
    if [ "$_hsc_rc" -eq 0 ] && [ "$_hsc_verdict" = "ok" ] && \
       { [ "$_hsc_detail" = "socks5-method-noauth" ] || [ -z "$_hsc_detail" ]; }; then
        HEALTH_SOCKS_VERDICT="ok"
        HEALTH_SOCKS_DETAIL=${_hsc_detail:-socks5-method-noauth}
        HEALTH_SOCKS_STAGE=${_hsc_stage:-validate}
        HEALTH_SOCKS_REASON=${_hsc_reason:-no-auth}
        HEALTH_SOCKS_DURATION_MS=$_hsc_duration
        return 0
    fi

    HEALTH_SOCKS_VERDICT=${_hsc_verdict:-failed}
    HEALTH_SOCKS_STAGE=${_hsc_stage:-helper}
    HEALTH_SOCKS_REASON=${_hsc_reason:-helper-error}
    HEALTH_SOCKS_DURATION_MS=$_hsc_duration
    if [ -n "$_hsc_detail" ]; then
        HEALTH_SOCKS_DETAIL=$_hsc_detail
    elif [ "$_hsc_rc" -eq 0 ]; then
        HEALTH_SOCKS_DETAIL="socks5-invalid-helper-output"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="invalid-output"
    else
        HEALTH_SOCKS_DETAIL="socks5-helper-rc-${_hsc_rc}"
    fi
    return 1
}
