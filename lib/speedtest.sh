#!/bin/sh
# shellcheck disable=SC2034
# Bounded HTTPS speed test over the local Psiphon SOCKS5 listener.
# No direct/WAN fallback; all failures are reported as errors, never as
# fabricated numbers.

speedtest_sanitize_message() {
    _ssm_in=${1:-}
    if [ "${UI_INITIALIZED:-0}" = 1 ]; then
        _ssm_in=$(printf '%s' "$_ssm_in" | ui_sanitize_stream)
    fi
    printf '%s' "$_ssm_in" | LC_ALL=C tr '\015\012\011' '   ' | LC_ALL=C tr -d '\000-\010\013-\037\177'
}

speedtest_emit_error() {
    _see_msg=$(speedtest_sanitize_message "${1:-}")
    if [ "${SPEEDTEST_JSON:-0}" = 1 ]; then
        printf '{"ok":false,"error":"%s"}\n' "$(printf '%s' "$_see_msg" | sed 's/["\\]/\\&/g')"
    else
        printf 'psiphon: speedtest: %s\n' "$_see_msg" >&2
    fi
}

speedtest_curl_capture() {
    _stcc_out=$1
    _stcc_err=$2
    _stcc_keep_err=$3
    shift 3
    if [ "$_stcc_keep_err" = 1 ]; then
        curl "$@" < /dev/null > "$_stcc_out" &
    else
        curl "$@" < /dev/null > "$_stcc_out" 2> "$_stcc_err" &
    fi
    SPEEDTEST_CURL_PID=$!
    wait "$SPEEDTEST_CURL_PID"
    _stcc_rc=$?
    SPEEDTEST_CURL_PID=""
    return "$_stcc_rc"
}

speedtest_run() {
    SPEEDTEST_JSON=0
    SPEEDTEST_CURL_PID=""
    _st_size=5
    _st_parallel=1
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --size)
                [ "$#" -ge 2 ] || { speedtest_emit_error "--size requires an integer 1..32"; return 2; }
                _st_size=$2
                shift 2 ;;
            --size=*)
                _st_size=${1#--size=}
                shift ;;
            --parallel)
                [ "$#" -ge 2 ] || { speedtest_emit_error "--parallel requires an integer 1..4"; return 2; }
                _st_parallel=$2
                shift 2 ;;
            --parallel=*)
                _st_parallel=${1#--parallel=}
                shift ;;
            --json)
                SPEEDTEST_JSON=1
                shift ;;
            *)
                speedtest_emit_error "unknown argument: $1"
                return 2 ;;
        esac
    done
    case "$_st_size" in
        ''|*[!0-9]*|0*) speedtest_emit_error "--size must be an integer 1..32"; return 2 ;;
    esac
    if [ "${#_st_size}" -gt 2 ]; then
        speedtest_emit_error "--size must be an integer 1..32"
        return 2
    fi
    if [ "$_st_size" -lt 1 ] || [ "$_st_size" -gt 32 ]; then
        speedtest_emit_error "--size must be an integer 1..32"
        return 2
    fi
    case "$_st_parallel" in
        1|2|3|4) ;;
        *) speedtest_emit_error "--parallel must be an integer 1..4"; return 2 ;;
    esac
    if ! command -v curl >/dev/null 2>&1; then
        speedtest_emit_error "curl not found in PATH"
        return 1
    fi
    load_settings 2>/dev/null || true
    if ! valid_port_value "$SOCKS_PORT"; then
        speedtest_emit_error "invalid SOCKS_PORT in settings"
        return 1
    fi
    compute_status
    compute_status_extras
    if [ "$STATUS_STATE" != "CONNECTED" ] || [ "$STATUS_TUNNEL_VERIFIED" != 1 ] || [ "$STATUS_TUNNEL_FRESH" != 1 ]; then
        speedtest_emit_error "requires a connected verified tunnel (state=$STATUS_STATE)"
        return 1
    fi
    if [ "$STATUS_LISTEN_STATE" != "loopback" ]; then
        speedtest_emit_error "requires the loopback SOCKS5 listener (listener=$STATUS_LISTEN_STATE)"
        return 1
    fi
    unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy NO_PROXY no_proxy
    umask 077
    _st_tmpbase=${TMPBASE:-/tmp}
    _st_work=$(mktemp -d "$_st_tmpbase/psiphon-speedtest.XXXXXX" 2>/dev/null) || {
        speedtest_emit_error "cannot create temporary directory"
        return 1
    }
    SPEEDTEST_TMP_DIR=$_st_work
    _st_socks="127.0.0.1:$SOCKS_PORT"
    _st_lat_url="https://speed.cloudflare.com/__down?bytes=0"
    _st_dl_url="https://speed.cloudflare.com/__down?bytes=$((_st_size * 1048576))"
    _st_hdr="HTTPS via SOCKS5 $_st_socks"

    _st_progress=0
    if [ "$SPEEDTEST_JSON" != 1 ] && [ "${UI_CONTROL:-0}" = 1 ]; then
        _st_progress=1
    fi
    if [ "$SPEEDTEST_JSON" != 1 ]; then
        ui_t speedtest_title; _st_title=$UI_MSG
        ui_card_begin "$_st_title"
        ui_t path; _st_lbl=$UI_MSG
        ui_t speedtest_path_value; ui_card_row "$_st_lbl" "$UI_MSG"
        ui_t target; ui_card_row "$UI_MSG" "$_st_socks"
        ui_card_end
        printf '\n'
        ui_t speedtest_measuring; printf '  %s\n' "$UI_MSG"
    fi

    _st_lat_file="$_st_work/latency"
    : > "$_st_lat_file"
    _st_i=1
    while [ "$_st_i" -le 3 ]; do
        speedtest_curl_capture "$_st_work/lat.out" "$_st_work/curl.err" 0 \
            -q -sS --socks5-hostname "$_st_socks" --proto =https \
            --connect-timeout 5 --max-time 10 -o /dev/null \
            -w '%{http_code} %{time_starttransfer}' "$_st_lat_url"
        _st_rc=$?
        if [ "$_st_rc" != 0 ]; then
            _st_err=$(head -n 1 "$_st_work/curl.err" 2>/dev/null | tr -d '\r')
            rm -rf "$_st_work"; SPEEDTEST_TMP_DIR=""
            if [ "$_st_rc" = 130 ] || [ "$_st_rc" = 143 ]; then
                return "$_st_rc"
            fi
            speedtest_emit_error "HTTPS latency failed (curl-rc-$_st_rc): $_st_err"
            return 1
        fi
        _st_res=$(cat "$_st_work/lat.out" 2>/dev/null || true)
        _st_code=${_st_res%% *}
        _st_ttfb=${_st_res#* }
        if [ "$_st_code" != "200" ]; then
            rm -rf "$_st_work"; SPEEDTEST_TMP_DIR=""
            speedtest_emit_error "HTTPS latency returned HTTP ${_st_code:-000}"
            return 1
        fi
        printf '%s\n' "$_st_ttfb" >> "$_st_lat_file"
        _st_i=$((_st_i + 1))
    done
    _st_median_ms=$(LC_ALL=C awk '
        { v[NR] = $1 * 1000 }
        END {
            for (i = 1; i <= NR; i++)
                for (j = i + 1; j <= NR; j++)
                    if (v[j] < v[i]) { t = v[i]; v[i] = v[j]; v[j] = t }
            if (NR == 0) exit 1
            if (NR % 2 == 1) printf "%.0f", v[(NR + 1) / 2]
            else printf "%.0f", (v[NR / 2] + v[NR / 2 + 1]) / 2
        }
    ' "$_st_lat_file")
    if [ -z "$_st_median_ms" ]; then
        rm -rf "$_st_work"; SPEEDTEST_TMP_DIR=""
        speedtest_emit_error "invalid latency result"
        return 1
    fi
    _st_eff_parallel=$_st_parallel
    if [ "$_st_parallel" -gt 1 ]; then
        if ! curl --help all 2>/dev/null | grep -F -- '--parallel' >/dev/null 2>&1 && \
           ! curl --help 2>/dev/null | grep -F -- '--parallel' >/dev/null 2>&1; then
            _st_eff_parallel=1
            if [ "$SPEEDTEST_JSON" != 1 ]; then
                printf '  Note: curl lacks --parallel; using 1 stream\n' >&2
            fi
        fi
    fi
    if [ "$SPEEDTEST_JSON" != 1 ]; then
        printf '  HTTPS TTFB: %s ms (median of 3)\n' "$_st_median_ms"
        if [ "$_st_eff_parallel" -gt 1 ]; then
            printf '  Downloading %s MiB via SOCKS5 %s (%s parallel streams)\n' "$_st_size" "$_st_socks" "$_st_eff_parallel"
        else
            printf '  Downloading %s MiB via SOCKS5 %s\n' "$_st_size" "$_st_socks"
        fi
    fi
    _st_expect=$((_st_size * 1048576))
    if [ "$_st_eff_parallel" -gt 1 ]; then
        _st_chunk=$((_st_expect / _st_eff_parallel))
        _st_rem=$((_st_expect - _st_chunk * _st_eff_parallel))
        _st_u1="https://speed.cloudflare.com/__down?bytes=$((_st_chunk + _st_rem))"
        _st_u2="https://speed.cloudflare.com/__down?bytes=$_st_chunk"
        set -- -q -sS --parallel --parallel-max "$_st_eff_parallel" \
            --socks5-hostname "$_st_socks" --proto =https \
            --connect-timeout 5 --max-time 60 \
            -w '%{http_code} %{size_download} %{time_starttransfer} %{time_total}\n' \
            -o /dev/null "$_st_u1"
        _st_pi=2
        while [ "$_st_pi" -le "$_st_eff_parallel" ]; do
            set -- "$@" -o /dev/null "$_st_u2"
            _st_pi=$((_st_pi + 1))
        done
        speedtest_curl_capture "$_st_work/dl.out" "$_st_work/dl.err" 0 "$@"
        _st_rc=$?
        if [ "$_st_rc" != 0 ]; then
            _st_cerr=$(head -n 1 "$_st_work/dl.err" 2>/dev/null | tr -d '\r')
            rm -rf "$_st_work"; SPEEDTEST_TMP_DIR=""
            if [ "$_st_rc" = 130 ] || [ "$_st_rc" = 143 ]; then
                return "$_st_rc"
            fi
            speedtest_emit_error "HTTPS download failed (curl-rc-$_st_rc): $_st_cerr"
            return 1
        fi
        _st_agg=$(LC_ALL=C awk '
            {
                if ($1 != "200") bad = 1
                sum += $2 + 0
                if (($4 + 0) > maxt) maxt = $4 + 0
            }
            END {
                if (bad || sum <= 0 || maxt <= 0) { print "0 0 0"; exit }
                printf "200 %d %.6f\n", sum, maxt
            }
        ' "$_st_work/dl.out")
        _st_code=${_st_agg%% *}
        _st_rest=${_st_agg#* }
        _st_bytes=${_st_rest%% *}
        _st_total=${_st_rest#* }
    else
        if [ "$_st_progress" = 1 ]; then
            speedtest_curl_capture "$_st_work/dl.out" "$_st_work/dl.err" 1 \
                -q -sS --socks5-hostname "$_st_socks" --proto =https \
                --connect-timeout 5 --max-time 60 -o /dev/null --progress-bar \
                -w '%{http_code} %{size_download} %{time_starttransfer} %{time_total}' "$_st_dl_url"
            _st_rc=$?
            printf '\r\033[K' >&2
        else
            speedtest_curl_capture "$_st_work/dl.out" "$_st_work/dl.err" 0 \
                -q -sS --socks5-hostname "$_st_socks" --proto =https \
                --connect-timeout 5 --max-time 60 -o /dev/null \
                -w '%{http_code} %{size_download} %{time_starttransfer} %{time_total}' "$_st_dl_url"
            _st_rc=$?
        fi
        if [ "$_st_rc" != 0 ]; then
            _st_cerr=$(head -n 1 "$_st_work/dl.err" 2>/dev/null | tr -d '\r')
            rm -rf "$_st_work"; SPEEDTEST_TMP_DIR=""
            if [ "$_st_rc" = 130 ] || [ "$_st_rc" = 143 ]; then
                return "$_st_rc"
            fi
            speedtest_emit_error "HTTPS download failed (curl-rc-$_st_rc): $_st_cerr"
            return 1
        fi
        _st_dl=$(cat "$_st_work/dl.out" 2>/dev/null || true)
        _st_code=${_st_dl%% *}
        _st_rest=${_st_dl#* }
        _st_bytes=${_st_rest%% *}
        _st_rest=${_st_rest#* }
        _st_start=${_st_rest%% *}
        _st_total=${_st_rest#* }
    fi
    if [ "$_st_code" != "200" ] || ! [ "$_st_bytes" -eq "$_st_expect" ] 2>/dev/null; then
        rm -rf "$_st_work"; SPEEDTEST_TMP_DIR=""
        speedtest_emit_error "unexpected HTTPS download response (HTTP ${_st_code:-000}, bytes=${_st_bytes:-0}/$_st_expect)"
        return 1
    fi
    _st_metrics=$(LC_ALL=C awk -v bytes="$_st_bytes" -v total="$_st_total" 'BEGIN {
        if (total + 0 <= 0) { print "0 0"; exit }
        mbps = (bytes * 8) / (total * 1000000)
        printf "%.1f %.1f", total, mbps
    }')
    _st_secs=${_st_metrics%% *}
    _st_mbps=${_st_metrics#* }
    rm -rf "$_st_work"
    SPEEDTEST_TMP_DIR=""
    if [ "$SPEEDTEST_JSON" = 1 ]; then
        printf '{"ok":true,"path":"socks5://127.0.0.1:%s","size_bytes":%s,"http_code":%s,"latency_ms_median":%s,"latency_samples":3,"download_seconds":%s,"throughput_mbps":%s,"parallel":%s,"parallel_requested":%s}\n' \
            "$SOCKS_PORT" "$_st_bytes" "$_st_code" "$_st_median_ms" "$_st_secs" "$_st_mbps" "$_st_eff_parallel" "$_st_parallel"
        return 0
    fi
    printf '\n'
    ui_t speedtest_title; _st_title=$UI_MSG
    ui_card_begin "$_st_title"
    ui_t path; _st_lbl=$UI_MSG
    ui_t speedtest_path_value; ui_card_row "$_st_lbl" "$UI_MSG"
    ui_t target; ui_card_row "$UI_MSG" "$_st_socks"
    ui_t https_ttfb; _st_lbl=$UI_MSG
    ui_tf speed_latency "$_st_median_ms" 3
    ui_card_row "$_st_lbl" "$UI_MSG"
    ui_t download; _st_lbl=$UI_MSG
    _st_mib=$(LC_ALL=C awk -v s="$_st_size" 'BEGIN { printf "%.1f MiB", s }')
    ui_tf speed_download "$_st_mib" "$_st_secs"
    ui_card_row "$_st_lbl" "$UI_MSG"
    ui_t throughput; _st_lbl=$UI_MSG
    ui_card_row "$_st_lbl" "$_st_mbps Mbit/s (average)"
    ui_t result; _st_lbl=$UI_MSG
    ui_t speedtest_completed
    ui_card_row "$_st_lbl" "$UI_G_OK $UI_MSG" ok
    ui_card_end
    return 0
}
