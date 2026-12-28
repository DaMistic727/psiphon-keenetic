#!/bin/sh
# Phase 3 PATH mock for install/update/doctor/region tests.
# Installed under several names (opkg, uname, od, df, id, ps, date, curl) and
# dispatches on basename. Behaviour is driven by small files under
# $P3_MOCK_CONF written by lib_p3.sh helpers; every invocation is logged to
# $P3_MOCK_CONF/<tool>.log so tests can assert exact tool usage.

TOOL=${0##*/}
CONF="${P3_MOCK_CONF:-}"

conf_get() {
    _cg_key=$1
    _cg_def=${2:-}
    if [ -n "$CONF" ] && [ -r "$CONF/$_cg_key" ]; then
        IFS= read -r _cg_val < "$CONF/$_cg_key" || [ -n "$_cg_val" ] || _cg_val=""
        printf '%s' "$_cg_val"
    else
        printf '%s' "$_cg_def"
    fi
}

log_call() {
    if [ -n "$CONF" ]; then
        mkdir -p "$CONF" 2>/dev/null || true
        printf '%s\n' "$*" >> "$CONF/$TOOL.log" 2>/dev/null || true
    fi
}

case "$TOOL" in
    opkg)
        log_call "args=$*"
        case "${1:-}" in
            print-architecture)
                if [ "$(conf_get opkg_arch_fail 0)" = "1" ]; then
                    exit 1
                fi
                if [ -n "$CONF" ] && [ -r "$CONF/opkg_arch_output" ]; then
                    cat "$CONF/opkg_arch_output"
                else
                    printf 'arch aarch64 10\narch all 1\narch noarch 1\n'
                fi
                ;;
            update)
                exit "$(conf_get opkg_update_rc 0)"
                ;;
            install)
                exit "$(conf_get opkg_install_rc 0)"
                ;;
            *)
                exit 0
                ;;
        esac
        exit 0
        ;;
    uname)
        log_call "args=$*"
        case "${1:-}" in
            -m)
                conf_get uname_m aarch64
                printf '\n'
                ;;
            -s)
                printf 'Linux\n'
                ;;
            *)
                printf 'Linux\n'
                ;;
        esac
        exit 0
        ;;
    od)
        log_call "args=$*"
        # Emulate stock BusyBox 1.38 od, which has no GNU-only -A/-t/-j/-N.
        case " $* " in
            *" -A"*|*" -t"*|*" -j"*|*" -N"*)
                echo "od: invalid option -- 'A'" >&2
                exit 1
                ;;
        esac
        if [ "$(conf_get od_fail 0)" = "1" ]; then
            exit 1
        fi
        if [ -n "$CONF" ] && [ -r "$CONF/od_byte" ]; then
            _od_byte=$(conf_get od_byte 1)
            _od_oct=$(printf '%03o' "$_od_byte" 2>/dev/null || printf '001')
            printf '0000000 %s\n' "$_od_oct"
            exit 0
        fi
        _od_real=${P3_REAL_OD:-/usr/bin/od}
        exec "$_od_real" "$@"
        ;;
    df)
        log_call "args=$*"
        if [ "$(conf_get df_fail 0)" = "1" ]; then
            echo "mock-df: failure requested" >&2
            exit 1
        fi
        _df_avail=$(conf_get df_avail 1048576)
        _df_path=""
        for _df_arg in "$@"; do
            case "$_df_arg" in
                -*) ;;
                *) _df_path=$_df_arg ;;
            esac
        done
        case "$_df_path" in
            */tmp)
                if [ -f "$CONF/df_avail_tmp" ]; then
                    _df_avail=$(conf_get df_avail_tmp "$_df_avail")
                fi
                ;;
        esac
        printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
        printf 'mockfs 104857600 0 %s 1%% /\n' "$_df_avail"
        exit 0
        ;;
    id)
        log_call "args=$*"
        case "${1:-}" in
            -u)
                conf_get id_u 1000
                printf '\n'
                ;;
            *)
                _id_u=$(conf_get id_u 1000)
                printf 'uid=%s gid=%s groups=%s\n' "$_id_u" "$_id_u" "$_id_u"
                ;;
        esac
        exit 0
        ;;
    ps)
        log_call "args=$*"
        if [ "$(conf_get ps_fail 0)" = "1" ]; then
            echo "mock-ps: failure requested" >&2
            exit 1
        fi
        case " $* " in
            *" -o "*|*" -p "*|*" -eo "*|*" -e "*)
                _ps_real=${P3_REAL_PS:-/bin/ps}
                exec "$_ps_real" "$@"
                ;;
        esac
        _ps_file=$(conf_get ps_output_file "")
        if [ -n "$_ps_file" ] && [ -r "$_ps_file" ]; then
            cat "$_ps_file"
        else
            _ps_out=$(conf_get ps_output "")
            if [ -n "$_ps_out" ]; then
                printf '%s\n' "$_ps_out"
            else
                printf 'PID USER TIME COMMAND\n'
                printf '1 root 0:00 init\n'
            fi
        fi
        exit 0
        ;;
    date)
        log_call "args=$*"
        _date_epoch=$(conf_get date_epoch "")
        if [ -n "$_date_epoch" ]; then
            for _date_arg in "$@"; do
                case "$_date_arg" in
                    +%s|+%s*)
                        printf '%s\n' "$_date_epoch"
                        exit 0
                        ;;
                esac
            done
        fi
        _date_real=${P3_REAL_DATE:-/bin/date}
        exec "$_date_real" "$@"
        ;;
    curl)
        if [ -z "$CONF" ]; then
            echo "mock-p3-curl: P3_MOCK_CONF is not set" >&2
            exit 1
        fi
        mkdir -p "$CONF" 2>/dev/null || true
        _raw_args=$*
        _curl_out=""
        _curl_url=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -o|--output)
                    shift
                    if [ "$#" -gt 0 ]; then
                        _curl_out=$1
                        shift
                    fi
                    ;;
                --output=*)
                    _curl_out=${1#--output=}
                    shift
                    ;;
                -o?*)
                    _curl_out=${1#-o}
                    shift
                    ;;
                --url)
                    shift
                    if [ "$#" -gt 0 ]; then
                        _curl_url=$1
                        shift
                    fi
                    ;;
                -w|--write-out|--connect-timeout|--max-time|--retry|--retry-delay|-m|-A|-H|-e|-x|-U|--user-agent|--header|--proxy|--noproxy|--proto|--proto-redir)
                    shift
                    if [ "$#" -gt 0 ]; then
                        shift
                    fi
                    ;;
                --write-out=*|--connect-timeout=*|--max-time=*|--retry=*|--retry-delay=*|--noproxy=*|--proxy=*|--proto=*|--proto-redir=*)
                    shift
                    ;;
                --)
                    shift
                    if [ "$#" -gt 0 ]; then
                        _curl_url=$1
                        shift
                    fi
                    ;;
                -*)
                    shift
                    ;;
                *)
                    _curl_url=$1
                    shift
                    ;;
            esac
        done
        printf 'url=%s out=%s args=%s\n' "$_curl_url" "$_curl_out" "$_raw_args" >> "$CONF/curl.log"
        _delay_match=$(conf_get curl_delay_match "")
        if [ -n "$_delay_match" ]; then
            case "$_curl_url" in
                *"$_delay_match"*)
                    : > "$CONF/curl_delay.marker"
                    sleep "$(conf_get curl_delay_sec 1)"
                    ;;
            esac
        fi
        _base=$(conf_get release_base "")
        if [ -n "$_base" ]; then
            case "$_curl_url" in
                "$_base"/*) ;;
                *)
                    echo "mock-p3-curl: unexpected release base URL: $_curl_url" >&2
                    exit 22
                    ;;
            esac
        fi
        _fail_match=$(conf_get curl_fail_match "")
        if [ -n "$_fail_match" ]; then
            case "$_curl_url" in
                *"$_fail_match"*)
                    exit "$(conf_get curl_fail_rc 22)"
                    ;;
            esac
        fi
        _global_rc=$(conf_get curl_rc 0)
        if [ "$_global_rc" != "0" ]; then
            exit "$_global_rc"
        fi
        case "$_curl_url" in
            */latest/download/*)
                _rel="latest/${_curl_url##*/latest/download/}"
                ;;
            */download/*)
                _rel="${_curl_url#*/download/}"
                ;;
            *)
                _rel=""
                ;;
        esac
        if [ -z "$_rel" ]; then
            echo "mock-p3-curl: cannot map URL: $_curl_url" >&2
            exit 22
        fi
        _src="${MOCK_RELEASE_DIR:-}/$_rel"
        if [ ! -r "$_src" ]; then
            echo "mock-p3-curl: missing fixture for $_curl_url ($_src)" >&2
            exit 22
        fi
        if [ -n "$_curl_out" ] && [ "$_curl_out" != "-" ]; then
            if ! cat "$_src" > "$_curl_out"; then
                exit 23
            fi
        else
            cat "$_src"
        fi
        exit 0
        ;;
    *)
        echo "mock-p3-tool: unknown tool name $TOOL" >&2
        exit 127
        ;;
esac
