#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 13 audit findings:
# - A-41: custom check does not rotate/fail on cached custom-failed when CUSTOM_CHECK_ROTATE=0 or URL/substr changed
# - A-42: generation change resets ST_LAST_GOOGLE_CHECK/ST_LAST_GOOGLE_COUNTRY for youtube/gemini/aistudio/ai profiles too
# - A-43: enabled custom check with empty URL or missing service helper returns LOCAL_ERROR instead of silent OK
# - A-61: status --kv / --json omits disabled, expired, or future-timestamped services.* verdicts
# - A-79: missing psiphon-probe under PROBE_ENGINE=utls logs fallback warning only once per watchdog invocation

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

make_s13_env() {
    S13_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/s13.XXXXXX")
    S13_PREFIX="$S13_ROOT/opt"
    S13_RUN="$S13_ROOT/tmp/psiphon/run"
    S13_STATE="$S13_ROOT/tmp/psiphon/state"
    S13_LOG="$S13_ROOT/tmp/psiphon/log"
    S13_MOCK="$S13_ROOT/mockbin"
    mkdir -p "$S13_PREFIX/etc/psiphon" "$S13_PREFIX/sbin" "$S13_PREFIX/bin" \
             "$S13_PREFIX/lib/psiphon/0.4.0/lib" \
             "$S13_RUN" "$S13_STATE" "$S13_LOG" "$S13_MOCK"
    cp "$REPO_DIR/etc/psiphon/settings.conf" "$S13_PREFIX/etc/psiphon/settings.conf"
    cp "$REPO_DIR/sbin/psiphon-watchdog" "$S13_PREFIX/sbin/psiphon-watchdog"
    cp "$REPO_DIR/sbin/psiphon-check-youtube" "$S13_PREFIX/sbin/psiphon-check-youtube"
    cp "$REPO_DIR/sbin/psiphon-check-gemini" "$S13_PREFIX/sbin/psiphon-check-gemini"
    cp "$REPO_DIR/sbin/psiphon-check-custom" "$S13_PREFIX/sbin/psiphon-check-custom"
    cp "$REPO_DIR/bin/psiphon" "$S13_PREFIX/bin/psiphon"
    cp "$REPO_DIR/lib/"*.sh "$S13_PREFIX/lib/psiphon/0.4.0/lib/"
    printf '0.4.0\n' > "$S13_PREFIX/lib/psiphon/current"
    chmod 755 "$S13_PREFIX/sbin/"* "$S13_PREFIX/bin/psiphon"

    # Mock curl: WAN 204, liveness 204, trace ip=198.51.100.2 loc=DE,
    # YouTube GL=DE, Gemini/AIStudio/Custom healthy 200.
    cat > "$S13_MOCK/curl" <<'EOF'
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
    *generate_204*)
        [ -n "$out" ] && : > "$out"
        [ -n "$wfmt" ] && printf '204'
        exit 0 ;;
    *cdn-cgi/trace*)
        [ -n "$out" ] && printf 'ip=198.51.100.2\nloc=DE\n' > "$out"
        [ -n "$wfmt" ] && printf '200'
        exit 0 ;;
    *youtube.com*)
        [ -n "$out" ] && printf '{"GL":"DE"}\n' > "$out"
        [ -n "$wfmt" ] && printf '200'
        exit 0 ;;
    *gemini.google.com/app*)
        [ -n "$out" ] && printf '"cfb2h":"boq_test_1","FdrFJe":"123456"\n' > "$out"
        [ -n "$wfmt" ] && printf '200'
        exit 0 ;;
    *StreamGenerate*)
        [ -n "$out" ] && printf 'SWML_DESCRIPTION ok\n' > "$out"
        [ -n "$wfmt" ] && printf '200'
        exit 0 ;;
    *aistudio.google.com*)
        [ -n "$out" ] && printf '<html>AI Studio</html>\n' > "$out"
        [ -n "$wfmt" ] && printf '200'
        exit 0 ;;
    *custom-ok*|*new-ok*)
        [ -n "$out" ] && printf 'custom-marker-ok\n' > "$out"
        [ -n "$wfmt" ] && printf '200'
        exit 0 ;;
    *)
        [ -n "$out" ] && printf 'mismatch\n' > "$out"
        [ -n "$wfmt" ] && printf '200'
        exit 0 ;;
esac
EOF
    chmod 755 "$S13_MOCK/curl"

    # Start fake supervisor + client processes matching expected argv
    for _p in psiphon-supervisor psiphon-tunnel-core; do
        cat > "$S13_PREFIX/sbin/$_p" <<'EOF'
#!/bin/sh
trap 'exit 0' TERM INT
while :; do sleep 10 & wait $! 2>/dev/null || true; done
EOF
        chmod 755 "$S13_PREFIX/sbin/$_p"
    done
    "$S13_PREFIX/sbin/psiphon-supervisor" </dev/null >/dev/null 2>&1 &
    S13_SUP_PID=$!
    "$S13_PREFIX/sbin/psiphon-tunnel-core" </dev/null >/dev/null 2>&1 &
    S13_CLI_PID=$!
    printf '%s\n' "$S13_SUP_PID" > "$S13_RUN/supervisor.pid"
    printf '%s\n' "$S13_CLI_PID" > "$S13_RUN/client.pid"
    printf '5\n' > "$S13_RUN/generation"
    _s13_now=$(date +%s)
    cat > "$S13_RUN/supervisor.state" <<EOF
state=running
restarts=0
last_exit=
backoff=5
started=$((_s13_now - 300))
client_started=$((_s13_now - 300))
updated=$((_s13_now - 300))
EOF
    cat > "$S13_ROOT/net_tcp" <<'EOF'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 0100007F:2A3A 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0000000000000000 100 0 0 10 0
EOF
    cat > "$S13_ROOT/net_tcp6" <<'EOF'
  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
EOF
    PSIPHON_NET_TCP_FILE="$S13_ROOT/net_tcp"
    PSIPHON_NET_TCP6_FILE="$S13_ROOT/net_tcp6"
    export PSIPHON_NET_TCP_FILE PSIPHON_NET_TCP6_FILE
}

cleanup_s13_env() {
    kill -TERM "${S13_SUP_PID:-}" "${S13_CLI_PID:-}" 2>/dev/null || true
    wait "${S13_SUP_PID:-}" "${S13_CLI_PID:-}" 2>/dev/null || true
    rm -rf "$S13_ROOT"
}

s13_set() {
    _k=$1
    _v=$2
    awk -v k="$_k" -v v="$_v" '
        index($0, k "=") == 1 { print k "=" v; found = 1; next }
        { print }
        END { if (!found) print k "=" v }
    ' "$S13_PREFIX/etc/psiphon/settings.conf" > "$S13_PREFIX/etc/psiphon/settings.conf.tmp"
    mv -f "$S13_PREFIX/etc/psiphon/settings.conf.tmp" "$S13_PREFIX/etc/psiphon/settings.conf"
}

# ---------------------------------------------------------------------------
# A-41: cached custom-failed never triggers failure when CUSTOM_CHECK_ROTATE=0 or URL changes
# ---------------------------------------------------------------------------
printf '\n--- A-41: custom check re-runs on cached custom-failed and config change ---\n'
make_s13_env
s13_set WATCHDOG_PROFILE custom
s13_set CHECK_CUSTOM 1
s13_set CUSTOM_CHECK_URL '"https://example.com/custom-ok"'
s13_set CUSTOM_CHECK_EXPECT_CODE 200
s13_set CUSTOM_CHECK_EXPECT_SUBSTR '"custom-marker-ok"'
s13_set CUSTOM_CHECK_ROTATE 0
s13_set CUSTOM_CHECK_INTERVAL_SEC 3600
s13_set BULK_TEST_MB 0
s13_set STARTUP_GRACE_SEC 1

_now=$(date +%s)
cat > "$S13_STATE/watchdog.state" <<EOF
state=BACKOFF
last_result=custom-failed
last_reason=http-500
last_error_class=endpoint
generation=5
last_check=$_now
last_success=0
last_custom_check=$_now
last_custom_verdict=custom-failed
updated=$_now
EOF

PSIPHON_ROOT="$S13_ROOT" PATH="$S13_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S13_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S13_ROOT/a41_1.out" 2>"$S13_ROOT/a41_1.err"
assert_rc "A-41 case1: cached custom-failed re-evaluated instead of failing when CUSTOM_CHECK_ROTATE=0" 0 "$?"
assert_eq "A-41 case1: state is OK" "OK" "$(kv_get "$S13_STATE/watchdog.state" state)"
assert_eq "A-41 case1: verdict updated to ok" "ok" "$(kv_get "$S13_STATE/watchdog.state" last_custom_verdict)"

# Case 2: URL changed to mismatching URL with CUSTOM_CHECK_ROTATE=1 inside interval -> must re-run immediately!
s13_set CUSTOM_CHECK_URL '"https://example.com/bad-page"'
s13_set CUSTOM_CHECK_ROTATE 1
PSIPHON_ROOT="$S13_ROOT" PATH="$S13_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S13_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S13_ROOT/a41_2.out" 2>"$S13_ROOT/a41_2.err"
assert_rc "A-41 case2: changed CUSTOM_CHECK_URL invalidates fresh ok cache and fails immediately" 1 "$?"
assert_eq "A-41 case2: last_result is custom-failed" "custom-failed" "$(kv_get "$S13_STATE/watchdog.state" last_result)"

# Case 3: EXPECT_SUBSTR changed while URL unchanged -> must re-run immediately!
s13_set CUSTOM_CHECK_URL '"https://example.com/custom-ok"'
s13_set CUSTOM_CHECK_EXPECT_SUBSTR '"custom-marker-ok"'
PSIPHON_ROOT="$S13_ROOT" PATH="$S13_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S13_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S13_ROOT/a41_3a.out" 2>"$S13_ROOT/a41_3a.err"
assert_rc "A-41 case3 prep: healthy custom check passes" 0 "$?"
s13_set CUSTOM_CHECK_EXPECT_SUBSTR '"never-present-substr"'
PSIPHON_ROOT="$S13_ROOT" PATH="$S13_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S13_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S13_ROOT/a41_3b.out" 2>"$S13_ROOT/a41_3b.err"
assert_rc "A-41 case3: changed CUSTOM_CHECK_EXPECT_SUBSTR invalidates cache and detects mismatch" 1 "$?"
cleanup_s13_env

# ---------------------------------------------------------------------------
# A-42: generation change resets ST_LAST_GOOGLE_CHECK/COUNTRY for ai/youtube profiles
# ---------------------------------------------------------------------------
printf '\n--- A-42: generation change resets google check state unconditionally ---\n'
make_s13_env
s13_set WATCHDOG_PROFILE ai
s13_set CHECK_YOUTUBE 0
s13_set GOOGLE_CHECK_INTERVAL_SEC 3600
s13_set YOUTUBE_CHECK_INTERVAL_SEC 3600
s13_set BULK_TEST_MB 0
s13_set STARTUP_GRACE_SEC 1

_now=$(date +%s)
# Previous generation=4 had denied google_country=RU checked just now; current generation is 5
cat > "$S13_STATE/watchdog.state" <<EOF
state=BACKOFF
last_result=google-denied
last_reason=denied-RU
last_error_class=endpoint
generation=4
last_check=$_now
last_google_check=$_now
last_google_country=RU
last_youtube_check=$_now
last_youtube_verdict=google-denied
updated=$_now
EOF

PSIPHON_ROOT="$S13_ROOT" PATH="$S13_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S13_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S13_ROOT/a42.out" 2>"$S13_ROOT/a42.err"
assert_rc "A-42: generation change under profile=ai resets old google check and passes with fresh GL=DE" 0 "$?"
assert_eq "A-42: last_google_country updated to DE (not stale RU)" "DE" \
    "$(kv_get "$S13_STATE/watchdog.state" last_google_country)"
cleanup_s13_env

# ---------------------------------------------------------------------------
# A-43: enabled custom without URL or missing helper returns LOCAL_ERROR
# ---------------------------------------------------------------------------
printf '\n--- A-43: missing CUSTOM_CHECK_URL or missing helper returns LOCAL_ERROR ---\n'
make_s13_env
s13_set WATCHDOG_PROFILE custom
s13_set CHECK_CUSTOM 1
s13_set CUSTOM_CHECK_URL '""'
s13_set BULK_TEST_MB 0
s13_set STARTUP_GRACE_SEC 1

PSIPHON_ROOT="$S13_ROOT" PATH="$S13_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S13_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S13_ROOT/a43_1.out" 2>"$S13_ROOT/a43_1.err"
assert_rc "A-43 case1: enabled custom with empty URL exits 3 (LOCAL_ERROR)" 3 "$?"
assert_eq "A-43 case1: state is LOCAL_ERROR" "LOCAL_ERROR" \
    "$(kv_get "$S13_STATE/watchdog.state" state)"
assert_eq "A-43 case1: last_result is custom-url-missing" "custom-url-missing" \
    "$(kv_get "$S13_STATE/watchdog.state" last_result)"

# Case 2: missing psiphon-check-gemini helper under WATCHDOG_PROFILE=gemini
s13_set WATCHDOG_PROFILE gemini
s13_set CHECK_CUSTOM 0
s13_set PROBE_ENGINE curl
rm -f "$S13_PREFIX/sbin/psiphon-check-gemini"
PSIPHON_ROOT="$S13_ROOT" PATH="$S13_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S13_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S13_ROOT/a43_2.out" 2>"$S13_ROOT/a43_2.err"
assert_rc "A-43 case2: missing gemini helper exits 3 (LOCAL_ERROR)" 3 "$?"
assert_eq "A-43 case2: state is LOCAL_ERROR" "LOCAL_ERROR" \
    "$(kv_get "$S13_STATE/watchdog.state" state)"
assert_contains "A-43 case2: reason identifies missing helper" \
    "$(kv_get "$S13_STATE/watchdog.state" last_reason)" "helper-missing"
cleanup_s13_env

# ---------------------------------------------------------------------------
# A-61: status --kv / --json omits disabled, expired, and future services.* verdicts
# ---------------------------------------------------------------------------
printf '\n--- A-61: status hides disabled, expired, and future service verdicts ---\n'
make_s13_env
s13_set WATCHDOG_PROFILE gemini
s13_set CHECK_YOUTUBE 1
s13_set CHECK_GEMINI 1
s13_set CHECK_AISTUDIO 0
s13_set CHECK_CUSTOM 1
s13_set CUSTOM_CHECK_URL '"https://example.com/ok"'
s13_set CHECK_INTERVAL_SEC 300
s13_set RETRY_INTERVAL_SEC 60
s13_set YOUTUBE_CHECK_INTERVAL_SEC 1800
s13_set GEMINI_CHECK_INTERVAL_SEC 1800
s13_set CUSTOM_CHECK_INTERVAL_SEC 1800

_now=$(date +%s)
cat > "$S13_STATE/watchdog.state" <<EOF
state=OK
last_result=ok
last_reason=ok
last_error_class=none
generation=5
last_check=$_now
last_success=$_now
last_exit_ip=198.51.100.2
last_country=DE
last_youtube_check=$_now
last_youtube_verdict=ok
last_gemini_check=$((_now - 7200))
last_gemini_verdict=ok
last_aistudio_check=$_now
last_aistudio_verdict=ok
last_custom_check=$((_now + 600))
last_custom_verdict=ok
updated=$_now
EOF

PSIPHON_ROOT="$S13_ROOT" "$TEST_SHELL_BIN" "$S13_PREFIX/bin/psiphon" status --kv \
    >"$S13_ROOT/a61_kv.out" 2>"$S13_ROOT/a61_kv.err"
assert_rc "A-61: status --kv exits 0" 0 "$?"
assert_eq "A-61: enabled fresh youtube verdict shown" "ok" \
    "$(kv_get "$S13_ROOT/a61_kv.out" services.youtube)"
assert_eq "A-61: expired gemini verdict omitted" "" \
    "$(kv_get "$S13_ROOT/a61_kv.out" services.gemini)"
assert_eq "A-61: disabled aistudio verdict omitted" "" \
    "$(kv_get "$S13_ROOT/a61_kv.out" services.aistudio)"
assert_eq "A-61: future-timestamp custom verdict omitted" "" \
    "$(kv_get "$S13_ROOT/a61_kv.out" services.custom)"

# Interval=0 (every cycle): stale if older than last_check - 5
s13_set CUSTOM_CHECK_INTERVAL_SEC 0
sed "s/^last_custom_check=.*/last_custom_check=$((_now - 120))/" \
    "$S13_STATE/watchdog.state" > "$S13_STATE/watchdog.state.tmp"
mv -f "$S13_STATE/watchdog.state.tmp" "$S13_STATE/watchdog.state"
PSIPHON_ROOT="$S13_ROOT" "$TEST_SHELL_BIN" "$S13_PREFIX/bin/psiphon" status --kv \
    >"$S13_ROOT/a61_kv2.out" 2>"$S13_ROOT/a61_kv2.err"
assert_eq "A-61: interval=0 verdict older than last_check is omitted" "" \
    "$(kv_get "$S13_ROOT/a61_kv2.out" services.custom)"

sed "s/^last_custom_check=.*/last_custom_check=$_now/" \
    "$S13_STATE/watchdog.state" > "$S13_STATE/watchdog.state.tmp"
mv -f "$S13_STATE/watchdog.state.tmp" "$S13_STATE/watchdog.state"
PSIPHON_ROOT="$S13_ROOT" "$TEST_SHELL_BIN" "$S13_PREFIX/bin/psiphon" status --kv \
    >"$S13_ROOT/a61_kv3.out" 2>"$S13_ROOT/a61_kv3.err"
assert_eq "A-61: interval=0 verdict matching last_check is shown" "ok" \
    "$(kv_get "$S13_ROOT/a61_kv3.out" services.custom)"
cleanup_s13_env

# ---------------------------------------------------------------------------
# A-79: PROBE_ENGINE=utls missing probe logs fallback warning only once per run
# ---------------------------------------------------------------------------
printf '\n--- A-79: single fallback warning per watchdog invocation ---\n'
make_s13_env
s13_set WATCHDOG_PROFILE ai
s13_set PROBE_ENGINE utls
s13_set BULK_TEST_MB 0
s13_set STARTUP_GRACE_SEC 1
rm -f "$S13_PREFIX/sbin/psiphon-probe"

PSIPHON_ROOT="$S13_ROOT" PATH="$S13_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S13_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S13_ROOT/a79.out" 2>"$S13_ROOT/a79.err"
assert_rc "A-79: watchdog falls back to curl and exits 0" 0 "$?"
_warn_cnt="$(grep -c 'psiphon-probe binary not found; falling back to curl' "$S13_LOG/watchdog.log" 2>/dev/null || true)"
[ -n "$_warn_cnt" ] || _warn_cnt=0
assert_eq "A-79: fallback warning logged exactly once across 3 checks" "1" "$_warn_cnt"
cleanup_s13_env

finish_tests
