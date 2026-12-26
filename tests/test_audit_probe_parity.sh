#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 16 shell half:
# - A-44: PROBE_ENGINE=utls passes --stalled-check to psiphon-probe and falls back
#         to psiphon-check-youtube when YOUTUBE_CAPTCHA_CHECK=1 or YOUTUBE_COMMENTS_CHECK=1
# - A-72: psiphon-check-gemini validates bl and f.sid tokens before building StreamGenerate URL

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

make_s16_env() {
    S16_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/s16.XXXXXX")
    S16_PREFIX="$S16_ROOT/opt"
    S16_RUN="$S16_ROOT/tmp/psiphon/run"
    S16_STATE="$S16_ROOT/tmp/psiphon/state"
    S16_LOG="$S16_ROOT/tmp/psiphon/log"
    S16_MOCK="$S16_ROOT/mockbin"
    mkdir -p "$S16_PREFIX/etc/psiphon" "$S16_PREFIX/sbin" "$S16_PREFIX/bin" \
             "$S16_PREFIX/lib/psiphon/0.4.0/lib" \
             "$S16_RUN" "$S16_STATE" "$S16_LOG" "$S16_MOCK"
    cp "$REPO_DIR/etc/psiphon/settings.conf" "$S16_PREFIX/etc/psiphon/settings.conf"
    cp "$REPO_DIR/sbin/psiphon-watchdog" "$S16_PREFIX/sbin/psiphon-watchdog"
    cp "$REPO_DIR/sbin/psiphon-check-youtube" "$S16_PREFIX/sbin/psiphon-check-youtube"
    cp "$REPO_DIR/sbin/psiphon-check-gemini" "$S16_PREFIX/sbin/psiphon-check-gemini"
    cp "$REPO_DIR/bin/psiphon" "$S16_PREFIX/bin/psiphon"
    cp "$REPO_DIR/lib/"*.sh "$S16_PREFIX/lib/psiphon/0.4.0/lib/"
    printf '0.4.0\n' > "$S16_PREFIX/lib/psiphon/current"
    chmod 755 "$S16_PREFIX/sbin/"* "$S16_PREFIX/bin/psiphon"

    cat > "$S16_ROOT/net_tcp" <<'EOF'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 0100007F:2A3A 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0000000000000000 100 0 0 10 0
EOF
    cat > "$S16_ROOT/net_tcp6" <<'EOF'
  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
EOF
    PSIPHON_NET_TCP_FILE="$S16_ROOT/net_tcp"
    PSIPHON_NET_TCP6_FILE="$S16_ROOT/net_tcp6"
    export PSIPHON_NET_TCP_FILE PSIPHON_NET_TCP6_FILE
}

s16_set() {
    _k=$1
    _v=$2
    awk -v k="$_k" -v v="$_v" '
        index($0, k "=") == 1 { print k "=" v; found = 1; next }
        { print }
        END { if (!found) print k "=" v }
    ' "$S16_PREFIX/etc/psiphon/settings.conf" > "$S16_PREFIX/etc/psiphon/settings.conf.tmp"
    mv -f "$S16_PREFIX/etc/psiphon/settings.conf.tmp" "$S16_PREFIX/etc/psiphon/settings.conf"
}

# ---------------------------------------------------------------------------
# A-44: PROBE_ENGINE=utls stalled-check forwarding & captcha/comments fallback
# ---------------------------------------------------------------------------
printf '\n--- A-44: probe --stalled-check forwarding and curl fallback for captcha/comments ---\n'
make_s16_env
for _p in psiphon-supervisor psiphon-tunnel-core; do
    cat > "$S16_PREFIX/sbin/$_p" <<'EOF'
#!/bin/sh
trap 'exit 0' TERM INT
while :; do sleep 10 & wait $! 2>/dev/null || true; done
EOF
    chmod 755 "$S16_PREFIX/sbin/$_p"
done
"$S16_PREFIX/sbin/psiphon-supervisor" </dev/null >/dev/null 2>&1 &
_s16_sup=$!
"$S16_PREFIX/sbin/psiphon-tunnel-core" </dev/null >/dev/null 2>&1 &
_s16_cli=$!
printf '%s\n' "$_s16_sup" > "$S16_RUN/supervisor.pid"
printf '%s\n' "$_s16_cli" > "$S16_RUN/client.pid"
printf '1\n' > "$S16_RUN/generation"
_now=$(date +%s)
cat > "$S16_RUN/supervisor.state" <<EOF
state=running
restarts=0
last_exit=
backoff=5
started=$((_now - 300))
client_started=$((_now - 300))
updated=$((_now - 300))
EOF

S16_PROBE_LOG="$S16_ROOT/probe.log"
S16_YT_LOG="$S16_ROOT/yt.log"
export S16_PROBE_LOG S16_YT_LOG
cat > "$S16_PREFIX/sbin/psiphon-probe" <<'EOF'
#!/bin/sh
printf 'probe %s\n' "$*" >> "$S16_PROBE_LOG"
printf 'verdict=ok detail=gl-DE gl=DE\n'
exit 0
EOF
cat > "$S16_PREFIX/sbin/psiphon-check-youtube" <<'EOF'
#!/bin/sh
printf 'curl-yt %s\n' "$*" >> "$S16_YT_LOG"
printf 'verdict=ok detail=gl-DE gl=DE\n'
exit 0
EOF
cat > "$S16_MOCK/curl" <<'EOF'
#!/bin/sh
out=""
wfmt=""
url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -w) wfmt=$2; shift 2 ;;
        -D|--connect-timeout|--max-time|--max-filesize|--proto|--proto-redir|--socks5-hostname|--noproxy|-H|-b|-c|--data-raw|--data-urlencode)
            shift 2 ;;
        --) shift; [ "$#" -gt 0 ] && { url=$1; shift; } ;;
        -*) shift ;;
        *) url=$1; shift ;;
    esac
done
case "$url" in
    *generate_204*) [ -n "$out" ] && : > "$out"; [ -n "$wfmt" ] && printf '204'; exit 0 ;;
    *cdn-cgi/trace*) [ -n "$out" ] && printf 'ip=198.51.100.7\nloc=DE\n' > "$out"; [ -n "$wfmt" ] && printf '200'; exit 0 ;;
esac
exit 0
EOF
chmod 755 "$S16_PREFIX/sbin/psiphon-probe" "$S16_PREFIX/sbin/psiphon-check-youtube" "$S16_MOCK/curl"

# Case 1: youtube profile, captcha=0, comments=0 -> probe called WITH --stalled-check
s16_set WATCHDOG_PROFILE youtube
s16_set PROBE_ENGINE utls
s16_set YOUTUBE_CAPTCHA_CHECK 0
s16_set YOUTUBE_COMMENTS_CHECK 0
s16_set YOUTUBE_CHECK_INTERVAL_SEC 0
s16_set BULK_TEST_MB 0
s16_set STARTUP_GRACE_SEC 1
: > "$S16_PROBE_LOG"; : > "$S16_YT_LOG"
PSIPHON_ROOT="$S16_ROOT" PATH="$S16_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S16_PREFIX/sbin/psiphon-watchdog" --no-rotate >"$S16_ROOT/a44_1.out" 2>&1
assert_rc "A-44 case1 (watchdog youtube): exits 0" 0 "$?"
assert_contains "A-44 case1 (watchdog youtube): passes --stalled-check to psiphon-probe" \
    "$(cat "$S16_PROBE_LOG")" "--stalled-check"
assert_eq "A-44 case1 (watchdog youtube): curl helper not invoked" "" "$(cat "$S16_YT_LOG")"

# Case 1b: CLI check --service youtube passes --stalled-check to probe when captcha=0 comments=0
: > "$S16_PROBE_LOG"; : > "$S16_YT_LOG"
PSIPHON_ROOT="$S16_ROOT" PATH="$S16_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S16_PREFIX/bin/psiphon" check --service youtube >"$S16_ROOT/a44_1b.out" 2>&1
assert_rc "A-44 case1b (CLI youtube): exits 0" 0 "$?"
assert_contains "A-44 case1b (CLI youtube): passes --stalled-check to psiphon-probe" \
    "$(cat "$S16_PROBE_LOG")" "--stalled-check"

# Case 2: google profile with CHECK_YOUTUBE=0 -> probe called WITHOUT --stalled-check
s16_set WATCHDOG_PROFILE google
s16_set CHECK_YOUTUBE 0
s16_set GOOGLE_CHECK_INTERVAL_SEC 0
: > "$S16_PROBE_LOG"; : > "$S16_YT_LOG"
PSIPHON_ROOT="$S16_ROOT" PATH="$S16_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S16_PREFIX/sbin/psiphon-watchdog" --no-rotate >"$S16_ROOT/a44_2.out" 2>&1
assert_rc "A-44 case2 (google profile): exits 0" 0 "$?"
assert_contains "A-44 case2 (google profile): invokes psiphon-probe" "$(cat "$S16_PROBE_LOG")" "--mode youtube"
assert_not_contains "A-44 case2 (google profile): omits --stalled-check" "$(cat "$S16_PROBE_LOG")" "--stalled-check"

# Case 3: YOUTUBE_CAPTCHA_CHECK=1 under PROBE_ENGINE=utls -> falls back to psiphon-check-youtube
s16_set WATCHDOG_PROFILE youtube
s16_set YOUTUBE_CAPTCHA_CHECK 1
s16_set YOUTUBE_COMMENTS_CHECK 0
: > "$S16_PROBE_LOG"; : > "$S16_YT_LOG"
PSIPHON_ROOT="$S16_ROOT" PATH="$S16_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S16_PREFIX/sbin/psiphon-watchdog" --no-rotate >"$S16_ROOT/a44_3.out" 2>&1
assert_rc "A-44 case3 (watchdog captcha=1): exits 0" 0 "$?"
assert_eq "A-44 case3 (watchdog captcha=1): probe bypassed for youtube" "" "$(cat "$S16_PROBE_LOG")"
assert_contains "A-44 case3 (watchdog captcha=1): curl helper invoked with --captcha 1" \
    "$(cat "$S16_YT_LOG")" "--captcha 1"

# Case 4: CLI check --service youtube with YOUTUBE_COMMENTS_CHECK=1 -> falls back to curl helper
s16_set YOUTUBE_CAPTCHA_CHECK 0
s16_set YOUTUBE_COMMENTS_CHECK 1
: > "$S16_PROBE_LOG"; : > "$S16_YT_LOG"
PSIPHON_ROOT="$S16_ROOT" PATH="$S16_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S16_PREFIX/bin/psiphon" check --service youtube >"$S16_ROOT/a44_4.out" 2>&1
assert_rc "A-44 case4 (CLI comments=1): exits 0" 0 "$?"
assert_eq "A-44 case4 (CLI comments=1): probe bypassed for youtube" "" "$(cat "$S16_PROBE_LOG")"
assert_contains "A-44 case4 (CLI comments=1): curl helper invoked with --comments 1" \
    "$(cat "$S16_YT_LOG")" "--comments 1"

kill -TERM "$_s16_sup" "$_s16_cli" 2>/dev/null || true
wait "$_s16_sup" "$_s16_cli" 2>/dev/null || true
rm -rf "$S16_ROOT"

# ---------------------------------------------------------------------------
# A-72: psiphon-check-gemini validates bl and f.sid tokens before URL interpolation
# ---------------------------------------------------------------------------
printf '\n--- A-72: psiphon-check-gemini rejects unsafe bl/f.sid tokens ---\n'
make_s16_env
S16_STREAM_CALLED="$S16_ROOT/stream.called"
export S16_STREAM_CALLED
cat > "$S16_MOCK/curl" <<'EOF'
#!/bin/sh
out=""
hdr=""
wfmt=""
url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -D) hdr=$2; shift 2 ;;
        -w) wfmt=$2; shift 2 ;;
        --connect-timeout|--max-time|--max-filesize|--proto|--proto-redir|--socks5-hostname|--noproxy|-H|-b|-c|--data-raw|--data-urlencode)
            shift 2 ;;
        --) shift; [ "$#" -gt 0 ] && { url=$1; shift; } ;;
        -*) shift ;;
        *) url=$1; shift ;;
    esac
done
[ -n "$hdr" ] && printf 'HTTP/1.1 200 OK\r\n\r\n' > "$hdr"
case "$url" in
    *gemini.google.com/app*)
        printf '%s\n' "$S16_APP_BODY" > "$out"
        [ -n "$wfmt" ] && printf '200'
        exit 0 ;;
    *StreamGenerate*)
        printf '%s\n' "$url" >> "$S16_STREAM_CALLED"
        printf 'SWML_DESCRIPTION ok\n' > "$out"
        [ -n "$wfmt" ] && printf '200'
        exit 0 ;;
esac
exit 0
EOF
chmod 755 "$S16_MOCK/curl"

# Case 1: injected & / # in bl
rm -f "$S16_STREAM_CALLED"
S16_APP_BODY='"cfb2h":"boq_1&evil=1#frag","FdrFJe":"12345"' PATH="$S16_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S16_PREFIX/sbin/psiphon-check-gemini" --socks 127.0.0.1:10810 --gemini 1 --aistudio 0 \
    >"$S16_ROOT/a72_1.out" 2>&1
assert_rc "A-72 case1: unsafe bl token exits 2 (inconclusive)" 2 "$?"
assert_contains "A-72 case1: reports unsupported-token-format" "$(cat "$S16_ROOT/a72_1.out")" "unsupported-token-format"
assert_file_absent "A-72 case1: StreamGenerate NOT called with unsafe bl" "$S16_STREAM_CALLED"

# Case 2: whitespace / special char in f.sid
rm -f "$S16_STREAM_CALLED"
S16_APP_BODY='"cfb2h":"boq_ok_1.0","FdrFJe":"12345 evil"' PATH="$S16_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S16_PREFIX/sbin/psiphon-check-gemini" --socks 127.0.0.1:10810 --gemini 1 --aistudio 0 \
    >"$S16_ROOT/a72_2.out" 2>&1
assert_rc "A-72 case2: unsafe f.sid token exits 2 (inconclusive)" 2 "$?"
assert_contains "A-72 case2: reports unsupported-token-format" "$(cat "$S16_ROOT/a72_2.out")" "unsupported-token-format"
assert_file_absent "A-72 case2: StreamGenerate NOT called with unsafe f.sid" "$S16_STREAM_CALLED"

# Case 3: valid realistic bl and negative numeric f.sid succeed
rm -f "$S16_STREAM_CALLED"
S16_APP_BODY='"cfb2h":"boq_assistant-bard-web-server_20250101.01_p0","FdrFJe":"-7123456789012345678"' PATH="$S16_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S16_PREFIX/sbin/psiphon-check-gemini" --socks 127.0.0.1:10810 --gemini 1 --aistudio 0 \
    >"$S16_ROOT/a72_3.out" 2>&1
assert_rc "A-72 case3: valid bl and f.sid tokens succeed (exit 0)" 0 "$?"
assert_file_exists "A-72 case3: StreamGenerate called for valid tokens" "$S16_STREAM_CALLED"
rm -rf "$S16_ROOT"

finish_tests
