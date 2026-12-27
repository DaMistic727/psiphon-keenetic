#!/bin/sh
# Mock curl used by the Phase 2 functional tests.
# Behaviour is driven by the data file $MOCK_CURL_DIR/conf.  Every call is
# appended to $MOCK_CURL_DIR/calls.log so tests can assert exact invocations.

DIR="${MOCK_CURL_DIR:-}"
if [ -z "$DIR" ]; then
    echo "mock-curl: MOCK_CURL_DIR is not set" >&2
    exit 1
fi
CONF="$DIR/conf"

wan_cf_rc=0
wan_cf_code=200
wan_gh_rc=0
wan_gh_code=200
live_rc=0
live_code=204
live_fail_times=0
live_fail_rc=7
live_fail_code=000
live_after_speed_rc=""
live_after_speed_code=""
trace_rc=0
trace_code=200
trace_ip=198.51.100.10
trace_loc=US
trace_body_file=""
google_rc=0
google_http=200
google_gl=US
google_body_file=""
yt_rss_rc=0
yt_rss_http=200
yt_rss_loc=""
yt_rss_body=""
yt_watch_rc=0
yt_watch_http=200
yt_watch_loc=""
yt_watch_body=""
yt_comments_rc=0
yt_comments_http=200
yt_comments_body=""
gem_app_rc=0
gem_app_http=200
gem_app_loc=""
gem_app_body='<html>"cfb2h":"boq_assistant-bard-web-server_2026","FdrFJe":"123456789"</html>'
gem_stream_rc=0
gem_stream_http=200
gem_stream_loc=""
gem_stream_body='["wrb.fr",null,"SWML_DESCRIPTION Berlin"]'
gsearch_rc=0
gsearch_http=200
gsearch_body='<html lang="en-US"></html>'
aistudio_rc=0
aistudio_http=200
aistudio_loc=""
aistudio_body='<html>Google AI Studio</html>'
custom_rc=0
custom_http=200
custom_body='OK-HEALTHY'
speed_rc=0
speed_http=200
speed_size=1048576
speed_start=0.1
speed_total=1.1
speed_emit_on_err=0
delay_url_match=""
delay_proxied=0
delay_sec=1

if [ -r "$CONF" ]; then
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            ''|'#'*) continue ;;
            *=*) ;;
            *) continue ;;
        esac
        _key=${_line%%=*}
        _val=${_line#*=}
        case "$_val" in
            \"*\") _val=${_val#\"}; _val=${_val%\"} ;;
            \'*\') _val=${_val#\'}; _val=${_val%\'} ;;
        esac
        case "$_key" in
            wan_cf_rc) wan_cf_rc=$_val ;;
            wan_cf_code) wan_cf_code=$_val ;;
            wan_gh_rc) wan_gh_rc=$_val ;;
            wan_gh_code) wan_gh_code=$_val ;;
            live_rc) live_rc=$_val ;;
            live_code) live_code=$_val ;;
            live_fail_times) live_fail_times=$_val ;;
            live_fail_rc) live_fail_rc=$_val ;;
            live_fail_code) live_fail_code=$_val ;;
            live_after_speed_rc) live_after_speed_rc=$_val ;;
            live_after_speed_code) live_after_speed_code=$_val ;;
            trace_rc) trace_rc=$_val ;;
            trace_ip) trace_ip=$_val ;;
            trace_loc) trace_loc=$_val ;;
            trace_body_file) trace_body_file=$_val ;;
            google_rc) google_rc=$_val ;;
            google_http) google_http=$_val ;;
            google_gl) google_gl=$_val ;;
            google_body_file) google_body_file=$_val ;;
            yt_rss_rc) yt_rss_rc=$_val ;;
            yt_rss_http) yt_rss_http=$_val ;;
            yt_rss_loc) yt_rss_loc=$_val ;;
            yt_rss_body) yt_rss_body=$_val ;;
            yt_watch_rc) yt_watch_rc=$_val ;;
            yt_watch_http) yt_watch_http=$_val ;;
            yt_watch_loc) yt_watch_loc=$_val ;;
            yt_watch_body) yt_watch_body=$_val ;;
            yt_comments_rc) yt_comments_rc=$_val ;;
            yt_comments_http) yt_comments_http=$_val ;;
            yt_comments_body) yt_comments_body=$_val ;;
            gem_app_rc) gem_app_rc=$_val ;;
            gem_app_http) gem_app_http=$_val ;;
            gem_app_loc) gem_app_loc=$_val ;;
            gem_app_body) gem_app_body=$_val ;;
            gem_stream_rc) gem_stream_rc=$_val ;;
            gem_stream_http) gem_stream_http=$_val ;;
            gem_stream_loc) gem_stream_loc=$_val ;;
            gem_stream_body) gem_stream_body=$_val ;;
            gsearch_rc) gsearch_rc=$_val ;;
            gsearch_http) gsearch_http=$_val ;;
            gsearch_body) gsearch_body=$_val ;;
            aistudio_rc) aistudio_rc=$_val ;;
            aistudio_http) aistudio_http=$_val ;;
            aistudio_loc) aistudio_loc=$_val ;;
            aistudio_body) aistudio_body=$_val ;;
            custom_rc) custom_rc=$_val ;;
            custom_http) custom_http=$_val ;;
            custom_body) custom_body=$_val ;;
            speed_rc) speed_rc=$_val ;;
            speed_http) speed_http=$_val ;;
            speed_size) speed_size=$_val ;;
            speed_start) speed_start=$_val ;;
            speed_total) speed_total=$_val ;;
            speed_emit_on_err) speed_emit_on_err=$_val ;;
            delay_url_match) delay_url_match=$_val ;;
            delay_proxied) delay_proxied=$_val ;;
            delay_sec) delay_sec=$_val ;;
            *) ;;
        esac
    done < "$CONF"
fi

out_file=""
hdr_file=""
write_out=""
socks=0
noproxy=0
url=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version)
            printf 'curl 8.10.0 (mock)\nFeatures: HTTP2 HTTPS-proxy\n'
            exit 0
            ;;
        --)
            shift
            if [ "$#" -gt 0 ]; then url=$1; shift; fi
            ;;
        --socks5-hostname)
            socks=1
            shift
            if [ "$#" -gt 0 ]; then shift; fi
            ;;
        --socks5-hostname=*)
            socks=1
            shift
            ;;
        --noproxy)
            shift
            if [ "$#" -gt 0 ]; then
                [ -n "$1" ] && noproxy=1
                shift
            fi
            ;;
        --noproxy=*)
            [ -n "${1#--noproxy=}" ] && noproxy=1
            shift
            ;;
        --connect-timeout|--max-time|--max-filesize|--proto|-H|-b|-c|-d|--data|--data-raw|--data-urlencode|-X)
            shift
            if [ "$#" -gt 0 ]; then shift; fi
            ;;
        -D)
            shift
            if [ "$#" -gt 0 ]; then hdr_file=$1; shift; fi
            ;;
        -o)
            shift
            if [ "$#" -gt 0 ]; then out_file=$1; shift; fi
            ;;
        -w)
            shift
            if [ "$#" -gt 0 ]; then write_out=$1; shift; fi
            ;;
        -*) shift ;;
        *)
            url=$1
            shift
            ;;
    esac
done

seq=0
if [ -r "$DIR/seq" ]; then
    IFS= read -r seq < "$DIR/seq" || true
fi
case "$seq" in
    ''|*[!0-9]*) seq=0 ;;
esac
seq=$((seq + 1))
printf '%s\n' "$seq" > "$DIR/seq"

{
    printf 'call seq=%s socks=%s noproxy=%s url=%s' \
        "$seq" "$socks" "$noproxy" "$url"
    if [ -n "${HTTPS_PROXY:-}" ] || [ -n "${HTTP_PROXY:-}" ] || \
       [ -n "${ALL_PROXY:-}" ] || [ -n "${https_proxy:-}" ] || \
       [ -n "${http_proxy:-}" ] || [ -n "${all_proxy:-}" ]; then
        printf ' proxy_env=set'
    else
        printf ' proxy_env=none'
    fi
    printf ' out=%s w=%s\n' "$out_file" "$write_out"
} >> "$DIR/calls.log"

cat="other"
case "$url" in
    *generate_204*) cat="live" ;;
    *youtube.com/feeds/videos.xml*) cat="yt_rss" ;;
    *youtube.com/watch*) cat="yt_watch" ;;
    *youtube.com/youtubei/v1/next*) cat="yt_comments" ;;
    *youtube.com*) cat="google" ;;
    *gemini.google.com/app*) cat="gem_app" ;;
    *gemini.google.com/*StreamGenerate*) cat="gem_stream" ;;
    *www.google.com/*hl=en*) cat="gsearch" ;;
    *aistudio.google.com*) cat="aistudio" ;;
    *custom.example.test*) cat="custom" ;;
    *speed.cloudflare.com*) cat="speed" ;;
    *cdn-cgi/trace*)
        if [ "$socks" = "1" ]; then
            cat="trace"
        else
            cat="wan_trace"
        fi
        ;;
    *api.github.com/zen*)
        if [ "$socks" = "1" ]; then
            cat="other"
        else
            cat="wan_gh"
        fi
        ;;
    *) cat="other" ;;
esac

if [ -n "$delay_url_match" ]; then
    if [ "$delay_proxied" != "1" ] || [ "$socks" = "1" ]; then
        case "$url" in
            *"$delay_url_match"*)
                : > "$DIR/delay.marker"
                sleep "$delay_sec"
                ;;
        esac
    fi
fi

rc=0
code=000
hdr_loc=""
body_file=""
body_text=""

case "$cat" in
    wan_trace)
        rc=$wan_cf_rc
        code=$wan_cf_code
        ;;
    wan_gh)
        rc=$wan_gh_rc
        code=$wan_gh_code
        ;;
    live)
        cnt=0
        if [ -r "$DIR/live.count" ]; then
            IFS= read -r cnt < "$DIR/live.count" || true
        fi
        case "$cnt" in
            ''|*[!0-9]*) cnt=0 ;;
        esac
        cnt=$((cnt + 1))
        printf '%s\n' "$cnt" > "$DIR/live.count"
        if [ -f "$DIR/speed.seen" ] && [ -n "$live_after_speed_rc" ]; then
            rc=$live_after_speed_rc
            code=${live_after_speed_code:-000}
        elif [ "$cnt" -le "$live_fail_times" ]; then
            rc=$live_fail_rc
            code=$live_fail_code
        else
            rc=$live_rc
            code=$live_code
        fi
        ;;
    trace)
        rc=$trace_rc
        code=$trace_code
        if [ -n "$trace_body_file" ] && [ -r "$trace_body_file" ]; then
            body_file=$trace_body_file
        else
            body_text="fl=1\n"
            if [ -n "$trace_ip" ]; then
                body_text="${body_text}ip=${trace_ip}\n"
            fi
            if [ -n "$trace_loc" ]; then
                body_text="${body_text}loc=${trace_loc}\n"
            fi
        fi
        ;;
    google)
        rc=$google_rc
        code=$google_http
        if [ -n "$google_body_file" ] && [ -r "$google_body_file" ]; then
            body_file=$google_body_file
        elif [ -n "$google_gl" ]; then
            body_text='<html>{"GL":"'"$google_gl"'"}</html>'
        else
            body_text='<html>nope</html>'
        fi
        ;;
    yt_rss)
        rc=$yt_rss_rc
        code=$yt_rss_http
        hdr_loc=$yt_rss_loc
        body_text=$yt_rss_body
        ;;
    yt_watch)
        rc=$yt_watch_rc
        code=$yt_watch_http
        hdr_loc=$yt_watch_loc
        body_text=$yt_watch_body
        ;;
    yt_comments)
        rc=$yt_comments_rc
        code=$yt_comments_http
        body_text=$yt_comments_body
        ;;
    gem_app)
        rc=$gem_app_rc
        code=$gem_app_http
        hdr_loc=$gem_app_loc
        body_text=$gem_app_body
        ;;
    gem_stream)
        rc=$gem_stream_rc
        code=$gem_stream_http
        hdr_loc=$gem_stream_loc
        body_text=$gem_stream_body
        ;;
    gsearch)
        rc=$gsearch_rc
        code=$gsearch_http
        body_text=$gsearch_body
        ;;
    aistudio)
        rc=$aistudio_rc
        code=$aistudio_http
        hdr_loc=$aistudio_loc
        body_text=$aistudio_body
        ;;
    custom)
        rc=$custom_rc
        code=$custom_http
        body_text=$custom_body
        ;;
    speed)
        : > "$DIR/speed.seen"
        rc=$speed_rc
        if [ "$rc" -ne 0 ] && [ "$speed_emit_on_err" != "1" ]; then
            code="000"
        else
            code=$speed_http
        fi
        ;;
    *)
        rc=0
        code=200
        ;;
esac

if [ -n "$hdr_file" ]; then
    {
        printf 'HTTP/2 %s\r\n' "$code"
        if [ -n "$hdr_loc" ]; then
            printf 'Location: %s\r\n' "$hdr_loc"
        fi
        printf '\r\n'
    } > "$hdr_file" 2>/dev/null || true
fi

if [ -n "$out_file" ] && [ "$out_file" != "/dev/null" ]; then
    if [ "$rc" -eq 0 ]; then
        if [ -n "$body_file" ]; then
            cat "$body_file" > "$out_file" 2>/dev/null || true
        elif [ -n "$body_text" ]; then
            printf '%b' "$body_text" > "$out_file"
        else
            : > "$out_file"
        fi
    else
        : > "$out_file" 2>/dev/null || true
    fi
fi

if [ -n "$write_out" ]; then
    case "$write_out" in
        *size_download*)
            if [ "$rc" -eq 0 ] || [ "$speed_emit_on_err" = "1" ]; then
                printf '%s %s %s %s' \
                    "$code" "$speed_size" "$speed_start" "$speed_total"
            else
                printf '000 0 0 0'
            fi
            ;;
        *http_code*)
            if [ "$rc" -eq 0 ]; then
                printf '%s' "$code"
            else
                printf '000'
            fi
            ;;
        *) ;;
    esac
fi

exit "$rc"
