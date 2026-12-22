#!/bin/sh
# Mock backend for TUI/front-end tests. Reads fixtures from $MOCK_TUI_STATE and
# records every invocation in $MOCK_TUI_STATE/calls.log. It never touches the
# network or real /opt paths.

set -u
STATE=${MOCK_TUI_STATE:-}
if [ -z "$STATE" ] || [ ! -d "$STATE" ]; then
    printf 'mock-psiphon-backend: MOCK_TUI_STATE is not a directory\n' >&2
    exit 2
fi
umask 077
printf '%s\n' "$*" >> "$STATE/calls.log" 2>/dev/null || true

emit_default() {
    _ed_name=$1
    _ed_default=$2
    if [ -r "$STATE/$_ed_name.out" ]; then
        cat "$STATE/$_ed_name.out"
    else
        printf '%s\n' "$_ed_default"
    fi
    if [ -r "$STATE/$_ed_name.err" ]; then
        cat "$STATE/$_ed_name.err" >&2
    fi
    if [ -r "$STATE/$_ed_name.rc" ]; then
        _ed_rc=$(sed -n '1p' "$STATE/$_ed_name.rc" 2>/dev/null | tr -d ' \t\r')
        case "$_ed_rc" in ''|*[!0-9]*) _ed_rc=1 ;; esac
        exit "$_ed_rc"
    fi
    exit 0
}

cmd=${1:-}
[ "$#" -gt 0 ] && shift

case "$cmd" in
    status)
        if [ "${1:-}" != "--kv" ]; then
            printf 'mock status: expected --kv\n' >&2
            exit 2
        fi
        if [ -r "$STATE/status.kv" ]; then
            cat "$STATE/status.kv"
        else
            cat <<'EOF'
state=CONNECTED
service.running=1
service.state=running
service.pid=100
service.uptime_sec=8048
client.running=1
client.pid=101
client.uptime_sec=8048
client.generation=1
tunnel.verified=1
tunnel.fresh=1
tunnel.stale=0
tunnel.exit_ip=203.0.113.42
tunnel.country=NL
tunnel.generation=1
tunnel.age_sec=8
tunnel.last_result=ok
tunnel.last_reason=ok
tunnel.error_class=none
listener.port=10810
listener.state=loopback
watchdog.enabled=1
watchdog.mode=daemon
watchdog.daemon_running=1
region.requested=
region.device=
version.project=0.2.0
version.installed=0.2.0
version.previous=0.1.3
version.rollback_available=1
memory.rss_kb=49356
autostart.enabled=1
http.enabled=0
config.valid=1
last_error=
EOF
        fi
        if [ -r "$STATE/status.err" ]; then cat "$STATE/status.err" >&2; fi
        if [ -r "$STATE/status.rc" ]; then
            _st_rc=$(sed -n '1p' "$STATE/status.rc" 2>/dev/null | tr -d ' \t\r')
            case "$_st_rc" in ''|*[!0-9]*) _st_rc=1 ;; esac
            exit "$_st_rc"
        fi
        exit 0
        ;;
    config)
        sub=${1:-}
        [ "$#" -gt 0 ] && shift
        case "$sub" in
            schema)
                if [ -r "$STATE/config.schema.tsv" ]; then
                    cat "$STATE/config.schema.tsv"
                else
                    printf 'mock config schema: missing fixture\n' >&2
                    exit 1
                fi
                exit 0
                ;;
            set)
                _cs_key=${1:-}
                _cs_val=${2:-}
                _cs_apply=${3:-}
                if [ -r "$STATE/config_set.out" ]; then
                    cat "$STATE/config_set.out"
                else
                    printf 'saved=1\nkey=%s\nvalue=%s\n' "$_cs_key" "$_cs_val"
                fi
                if [ -r "$STATE/config_set.err" ]; then cat "$STATE/config_set.err" >&2; fi
                if [ -r "$STATE/config_set.rc" ]; then
                    _cs_rc=$(sed -n '1p' "$STATE/config_set.rc" 2>/dev/null | tr -d ' \t\r')
                    case "$_cs_rc" in ''|*[!0-9]*) _cs_rc=1 ;; esac
                    exit "$_cs_rc"
                fi
                exit 0
                ;;
            *)
                printf 'mock config: unknown subcommand\n' >&2
                exit 2
                ;;
        esac
        ;;
    regions)
        emit_default regions "confirmed=0" ;;
    region)
        emit_default cmd_region "psiphon: region set" ;;
    start|stop|restart|rotate)
        emit_default "cmd_$cmd" "psiphon: $cmd" ;;
    autostart)
        emit_default cmd_autostart "enabled=1" ;;
    check)
        emit_default check "psiphon-watchdog: state=OK" ;;
    doctor)
        emit_default doctor "OK  root: running as root" ;;
    report)
        _rp_path=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --output) _rp_path=${2:-}; shift 2 ;;
                *) shift ;;
            esac
        done
        if [ -r "$STATE/report.rc" ]; then
            _rp_rc=$(sed -n '1p' "$STATE/report.rc" 2>/dev/null | tr -d ' \t\r')
            case "$_rp_rc" in ''|*[!0-9]*) _rp_rc=1 ;; esac
            if [ "$_rp_rc" != 0 ]; then
                [ -r "$STATE/report.err" ] && cat "$STATE/report.err" >&2
                exit "$_rp_rc"
            fi
        fi
        if [ -n "$_rp_path" ]; then
            (umask 077; printf 'mock diagnostic report\n' > "$_rp_path") || exit 1
        fi
        printf 'psiphon: report saved\n'
        exit 0
        ;;
    export)
        _ex_fmt=${1:-socks5}
        if [ -r "$STATE/export_${_ex_fmt}.out" ]; then
            cat "$STATE/export_${_ex_fmt}.out"
        elif [ -r "$STATE/export_${_ex_fmt}.rc" ]; then
            :
        else
            case "$_ex_fmt" in
                socks5) printf 'socks5://127.0.0.1:10810\n' ;;
                http) printf 'http://127.0.0.1:8080\n' ;;
                *) printf 'mock export: %s\n' "$_ex_fmt" ;;
            esac
        fi
        if [ -r "$STATE/export_${_ex_fmt}.err" ]; then cat "$STATE/export_${_ex_fmt}.err" >&2; fi
        if [ -r "$STATE/export_${_ex_fmt}.rc" ]; then
            _ex_rc=$(sed -n '1p' "$STATE/export_${_ex_fmt}.rc" 2>/dev/null | tr -d ' \t\r')
            case "$_ex_rc" in ''|*[!0-9]*) _ex_rc=1 ;; esac
            exit "$_ex_rc"
        fi
        exit 0
        ;;
    update)
        if [ "${1:-}" = "--check" ] && [ "${2:-}" = "--json" ]; then
            if [ -r "$STATE/update_check.out" ]; then
                cat "$STATE/update_check.out"
            else
                printf '{"installed":"0.1.3","available":"0.2.0","update_available":true}\n'
            fi
            [ -r "$STATE/update_check.err" ] && cat "$STATE/update_check.err" >&2
            if [ -r "$STATE/update_check.rc" ]; then
                _uc_rc=$(sed -n '1p' "$STATE/update_check.rc" 2>/dev/null | tr -d ' \t\r')
                case "$_uc_rc" in ''|*[!0-9]*) _uc_rc=1 ;; esac
                exit "$_uc_rc"
            fi
            exit 0
        fi
        emit_default update "psiphon: updated" ;;
    rollback)
        emit_default rollback "psiphon: rolled back" ;;
    uninstall)
        emit_default uninstall "psiphon: uninstalled" ;;
    speedtest)
        if [ -r "$STATE/speedtest.out" ]; then
            cat "$STATE/speedtest.out"
        else
            cat <<'EOF'
╭─ Speed test ──────────────────────────────╮
│ HTTPS TTFB   142 ms (median of 3)         │
│ Download     5.0 MiB in 12.4 s            │
│ Throughput   3.4 Mbit/s (average)         │
│ Result       ✓ Completed                  │
╰───────────────────────────────────────────╯
EOF
        fi
        [ -r "$STATE/speedtest.err" ] && cat "$STATE/speedtest.err" >&2
        if [ -r "$STATE/speedtest.sleep" ]; then
            _sp_sleep=$(sed -n '1p' "$STATE/speedtest.sleep" 2>/dev/null | tr -d ' \t\r')
            case "$_sp_sleep" in ''|*[!0-9]*) _sp_sleep=0 ;; esac
            trap 'exit 130' INT
            trap 'exit 143' TERM
            _sp_i=0
            while [ "$_sp_i" -lt "$_sp_sleep" ]; do
                sleep 1 &
                wait $! 2>/dev/null || exit 130
                _sp_i=$((_sp_i + 1))
            done
        fi
        if [ -r "$STATE/speedtest.rc" ]; then
            _sp_rc=$(sed -n '1p' "$STATE/speedtest.rc" 2>/dev/null | tr -d ' \t\r')
            case "$_sp_rc" in ''|*[!0-9]*) _sp_rc=1 ;; esac
            exit "$_sp_rc"
        fi
        exit 0
        ;;
    logs)
        _lg_src=client
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --follow) shift ;;
                client|supervisor|watchdog) _lg_src=$1; shift ;;
                *) shift ;;
            esac
        done
        if [ -r "$STATE/logs_${_lg_src}.out" ]; then
            cat "$STATE/logs_${_lg_src}.out"
        elif [ -r "$STATE/logs.out" ]; then
            cat "$STATE/logs.out"
        else
            printf 'mock log line for %s\n' "$_lg_src"
        fi
        if [ -r "$STATE/logs_follow_static" ]; then
            exit 0
        fi
        trap 'exit 130' INT
        trap 'exit 143' TERM
        while :; do
            sleep 1 &
            wait $! 2>/dev/null || exit 130
        done
        ;;
    *)
        printf 'mock backend: unsupported command: %s\n' "$cmd" >&2
        exit 2
        ;;
esac
