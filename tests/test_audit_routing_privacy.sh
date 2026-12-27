#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 14 audit findings:
# - A-20: psiphon-check-{custom,youtube,gemini} unset ambient proxy/NO_PROXY vars and pass --noproxy ""
# - A-21: lib/report.sh redacts CUSTOM_CHECK_URL and CUSTOM_CHECK_EXPECT_SUBSTR in diagnostic reports
# - A-54: entrypoints ensure $PREFIX/sbin:$PREFIX/bin are on PATH even under minimal cron PATH
# - A-55: fetch_trace() in psiphon-watchdog enforces --max-filesize 16384 and HTTP 200

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

make_s14_env() {
    S14_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/s14.XXXXXX")
    S14_PREFIX="$S14_ROOT/opt"
    S14_RUN="$S14_ROOT/tmp/psiphon/run"
    S14_STATE="$S14_ROOT/tmp/psiphon/state"
    S14_LOG="$S14_ROOT/tmp/psiphon/log"
    S14_MOCK="$S14_ROOT/mockbin"
    mkdir -p "$S14_PREFIX/etc/psiphon" "$S14_PREFIX/sbin" "$S14_PREFIX/bin" \
             "$S14_PREFIX/lib/psiphon/0.4.0/lib" \
             "$S14_RUN" "$S14_STATE" "$S14_LOG" "$S14_MOCK"
    cp "$REPO_DIR/etc/psiphon/settings.conf" "$S14_PREFIX/etc/psiphon/settings.conf"
    cp "$REPO_DIR/sbin/psiphon-watchdog" "$S14_PREFIX/sbin/psiphon-watchdog"
    cp "$REPO_DIR/sbin/psiphon-watchdogd" "$S14_PREFIX/sbin/psiphon-watchdogd"
    cp "$REPO_DIR/sbin/psiphon-run" "$S14_PREFIX/sbin/psiphon-run"
    cp "$REPO_DIR/sbin/psiphon-check-youtube" "$S14_PREFIX/sbin/psiphon-check-youtube"
    cp "$REPO_DIR/sbin/psiphon-check-gemini" "$S14_PREFIX/sbin/psiphon-check-gemini"
    cp "$REPO_DIR/sbin/psiphon-check-custom" "$S14_PREFIX/sbin/psiphon-check-custom"
    cp "$REPO_DIR/sbin/psiphon-ndm" "$S14_PREFIX/sbin/psiphon-ndm"
    cp "$REPO_DIR/bin/psiphon" "$S14_PREFIX/bin/psiphon"
    cp "$REPO_DIR/lib/"*.sh "$S14_PREFIX/lib/psiphon/0.4.0/lib/"
    printf '0.4.0\n' > "$S14_PREFIX/lib/psiphon/current"
    chmod 755 "$S14_PREFIX/sbin/"* "$S14_PREFIX/bin/psiphon"
}

s14_set() {
    _k=$1
    _v=$2
    awk -v k="$_k" -v v="$_v" '
        index($0, k "=") == 1 { print k "=" v; found = 1; next }
        { print }
        END { if (!found) print k "=" v }
    ' "$S14_PREFIX/etc/psiphon/settings.conf" > "$S14_PREFIX/etc/psiphon/settings.conf.tmp"
    mv -f "$S14_PREFIX/etc/psiphon/settings.conf.tmp" "$S14_PREFIX/etc/psiphon/settings.conf"
}

# ---------------------------------------------------------------------------
# A-20: psiphon-check-* clear ambient NO_PROXY/proxy env and pass --noproxy ""
# ---------------------------------------------------------------------------
printf '\n--- A-20: psiphon-check-* sanitize proxy env and pass --noproxy "" ---\n'
make_s14_env
S14_SPY_LOG="$S14_ROOT/curl.spy"
export S14_SPY_LOG
cat > "$S14_MOCK/curl" <<'EOF'
#!/bin/sh
out=""
hdr=""
wfmt=""
url=""
saw_noproxy_empty=0
saw_socks=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --noproxy)
            [ "$#" -ge 2 ] && [ -z "$2" ] && saw_noproxy_empty=1
            shift 2 ;;
        --noproxy=)
            saw_noproxy_empty=1
            shift ;;
        --socks5-hostname)
            saw_socks=1
            shift 2 ;;
        -o) out=$2; shift 2 ;;
        -D) hdr=$2; shift 2 ;;
        -w) wfmt=$2; shift 2 ;;
        --connect-timeout|--max-time|--max-filesize|--proto|--proto-redir|-H|-b|-c|--data-raw|--data-urlencode)
            shift 2 ;;
        --) shift; [ "$#" -gt 0 ] && { url=$1; shift; } ;;
        -*) shift ;;
        *) url=$1; shift ;;
    esac
done
printf 'noproxy_empty=%s socks=%s NO_PROXY=%s no_proxy=%s HTTP_PROXY=%s HTTPS_PROXY=%s ALL_PROXY=%s\n' \
    "$saw_noproxy_empty" "$saw_socks" \
    "${NO_PROXY:-}" "${no_proxy:-}" "${HTTP_PROXY:-}" "${HTTPS_PROXY:-}" "${ALL_PROXY:-}" \
    >> "$S14_SPY_LOG"
[ -n "$hdr" ] && printf 'HTTP/1.1 200 OK\r\n\r\n' > "$hdr"
case "$url" in
    *youtube.com*)
        [ -n "$out" ] && printf '{"GL":"DE"}\n' > "$out" ;;
    *gemini.google.com/app*)
        [ -n "$out" ] && printf '"cfb2h":"boq_1","FdrFJe":"99"\n' > "$out" ;;
    *StreamGenerate*)
        [ -n "$out" ] && printf 'SWML_DESCRIPTION ok\n' > "$out" ;;
    *aistudio.google.com*)
        [ -n "$out" ] && printf '<html>AI Studio</html>\n' > "$out" ;;
    *)
        [ -n "$out" ] && printf 'ok-body\n' > "$out" ;;
esac
[ -n "$wfmt" ] && printf '200'
exit 0
EOF
chmod 755 "$S14_MOCK/curl"

for _helper in custom youtube gemini; do
    : > "$S14_SPY_LOG"
    case "$_helper" in
        custom)
            NO_PROXY='*' no_proxy='*' HTTP_PROXY='http://127.0.0.1:1' HTTPS_PROXY='http://127.0.0.1:1' ALL_PROXY='http://127.0.0.1:1' \
                http_proxy='http://127.0.0.1:1' https_proxy='http://127.0.0.1:1' all_proxy='http://127.0.0.1:1' \
                PATH="$S14_MOCK:$PATH" "$TEST_SHELL_BIN" "$S14_PREFIX/sbin/psiphon-check-custom" \
                --socks 127.0.0.1:10810 --url https://example.com/ok --expect-code 200 \
                >"$S14_ROOT/a20_${_helper}.out" 2>&1
            ;;
        youtube)
            NO_PROXY='*' no_proxy='*' HTTP_PROXY='http://127.0.0.1:1' HTTPS_PROXY='http://127.0.0.1:1' ALL_PROXY='http://127.0.0.1:1' \
                http_proxy='http://127.0.0.1:1' https_proxy='http://127.0.0.1:1' all_proxy='http://127.0.0.1:1' \
                PATH="$S14_MOCK:$PATH" "$TEST_SHELL_BIN" "$S14_PREFIX/sbin/psiphon-check-youtube" \
                --socks 127.0.0.1:10810 \
                >"$S14_ROOT/a20_${_helper}.out" 2>&1
            ;;
        gemini)
            NO_PROXY='*' no_proxy='*' HTTP_PROXY='http://127.0.0.1:1' HTTPS_PROXY='http://127.0.0.1:1' ALL_PROXY='http://127.0.0.1:1' \
                http_proxy='http://127.0.0.1:1' https_proxy='http://127.0.0.1:1' all_proxy='http://127.0.0.1:1' \
                PATH="$S14_MOCK:$PATH" "$TEST_SHELL_BIN" "$S14_PREFIX/sbin/psiphon-check-gemini" \
                --socks 127.0.0.1:10810 --gemini 1 --aistudio 1 \
                >"$S14_ROOT/a20_${_helper}.out" 2>&1
            ;;
    esac
    assert_rc "A-20 ($_helper): helper exits 0" 0 "$?"
    _spy="$(cat "$S14_SPY_LOG")"
    assert_contains "A-20 ($_helper): curl receives --noproxy \"\" and --socks5-hostname" \
        "$_spy" "noproxy_empty=1 socks=1"
    assert_contains "A-20 ($_helper): ambient NO_PROXY and proxy vars cleared" \
        "$_spy" "NO_PROXY= no_proxy= HTTP_PROXY= HTTPS_PROXY= ALL_PROXY="
done
rm -rf "$S14_ROOT"

# ---------------------------------------------------------------------------
# A-21: lib/report.sh redacts CUSTOM_CHECK_URL and CUSTOM_CHECK_EXPECT_SUBSTR
# ---------------------------------------------------------------------------
printf '\n--- A-21: diagnostic report redacts CUSTOM_CHECK_URL and CUSTOM_CHECK_EXPECT_SUBSTR ---\n'
make_s14_env
s14_set CUSTOM_CHECK_URL '"https://secret.internal.example/hook?token=xyz99&tenant=acme"'
s14_set CUSTOM_CHECK_EXPECT_SUBSTR '"canary-secret-phrase-42"'

PSIPHON_ROOT="$S14_ROOT" "$TEST_SHELL_BIN" "$S14_PREFIX/bin/psiphon" report \
    --output "$S14_ROOT/diag.txt" --force >"$S14_ROOT/a21.out" 2>"$S14_ROOT/a21.err"
assert_rc "A-21: psiphon report exits 0" 0 "$?"
_rep="$(cat "$S14_ROOT/diag.txt")"
assert_not_contains "A-21: CUSTOM_CHECK_URL host not leaked in report" "$_rep" "secret.internal.example"
assert_not_contains "A-21: CUSTOM_CHECK_URL query not leaked in report" "$_rep" "xyz99"
assert_not_contains "A-21: CUSTOM_CHECK_EXPECT_SUBSTR not leaked in report" "$_rep" "canary-secret-phrase-42"
if printf '%s\n' "$_rep" | grep -Eq '^CUSTOM_CHECK_URL[[:space:]]+\[redacted\]'; then
    pass "A-21: CUSTOM_CHECK_URL shows [redacted]"
else
    fail "A-21: CUSTOM_CHECK_URL shows [redacted]"
fi
if printf '%s\n' "$_rep" | grep -Eq '^CUSTOM_CHECK_EXPECT_SUBSTR[[:space:]]+\[redacted\]'; then
    pass "A-21: CUSTOM_CHECK_EXPECT_SUBSTR shows [redacted]"
else
    fail "A-21: CUSTOM_CHECK_EXPECT_SUBSTR shows [redacted]"
fi

# Empty values remain empty (not [redacted])
s14_set CUSTOM_CHECK_URL '""'
s14_set CUSTOM_CHECK_EXPECT_SUBSTR '""'
PSIPHON_ROOT="$S14_ROOT" "$TEST_SHELL_BIN" "$S14_PREFIX/bin/psiphon" report \
    --output "$S14_ROOT/diag-empty.txt" --force >"$S14_ROOT/a21e.out" 2>"$S14_ROOT/a21e.err"
assert_rc "A-21 empty: psiphon report exits 0" 0 "$?"
_repe="$(cat "$S14_ROOT/diag-empty.txt")"
if printf '%s\n' "$_repe" | grep -Eq '^CUSTOM_CHECK_URL[[:space:]]+\[redacted\]'; then
    fail "A-21 empty: empty CUSTOM_CHECK_URL not shown as [redacted]"
else
    pass "A-21 empty: empty CUSTOM_CHECK_URL not shown as [redacted]"
fi
if printf '%s\n' "$_repe" | grep -Eq '^CUSTOM_CHECK_EXPECT_SUBSTR[[:space:]]+\[redacted\]'; then
    fail "A-21 empty: empty CUSTOM_CHECK_EXPECT_SUBSTR not shown as [redacted]"
else
    pass "A-21 empty: empty CUSTOM_CHECK_EXPECT_SUBSTR not shown as [redacted]"
fi
rm -rf "$S14_ROOT"

# ---------------------------------------------------------------------------
# A-54: cron minimal PATH still locates $PREFIX/bin/curl
# ---------------------------------------------------------------------------
printf '\n--- A-54: minimal cron PATH includes Entware prefix bin/sbin ---\n'
make_s14_env
S14_MINBIN="$S14_ROOT/minbin"
mkdir -p "$S14_MINBIN"
for _u in sh awk sed grep tr cat rm mv mkdir chmod mktemp date wc head tail cut cp ln readlink kill sleep ps; do
    _p="$(command -v "$_u" 2>/dev/null || true)"
    [ -n "$_p" ] && ln -sf "$_p" "$S14_MINBIN/$_u"
done
# Place mock curl ONLY in $PREFIX/bin (simulating /opt/bin/curl on Keenetic)
cat > "$S14_PREFIX/bin/curl" <<'EOF'
#!/bin/sh
out=""
wfmt=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -w) wfmt=$2; shift 2 ;;
        -D|--connect-timeout|--max-time|--max-filesize|--proto|--proto-redir|--socks5-hostname|--noproxy|-H|-b|-c|--data-raw|--data-urlencode)
            shift 2 ;;
        *) shift ;;
    esac
done
[ -n "$out" ] && printf 'ok-from-entware\n' > "$out"
[ -n "$wfmt" ] && printf '200'
exit 0
EOF
chmod 755 "$S14_PREFIX/bin/curl"

# Without Entware PATH bootstrap, psiphon-check-custom fails to find curl!
PSIPHON_ROOT="$S14_ROOT" PATH="$S14_MINBIN" \
    "$TEST_SHELL_BIN" "$S14_PREFIX/sbin/psiphon-check-custom" \
    --socks 127.0.0.1:10810 --url https://example.com/ok --expect-code 200 \
    >"$S14_ROOT/a54_cu.out" 2>"$S14_ROOT/a54_cu.err"
assert_rc "A-54: psiphon-check-custom finds $PREFIX/bin/curl under minimal cron PATH" 0 "$?"

# Also verify psiphon-watchdogd --once runs under minimal cron PATH
cat > "$S14_PREFIX/sbin/psiphon-watchdog" <<'EOF'
#!/bin/sh
command -v curl >/dev/null 2>&1 || exit 99
exit 0
EOF
chmod 755 "$S14_PREFIX/sbin/psiphon-watchdog"
PSIPHON_ROOT="$S14_ROOT" PATH="$S14_MINBIN" \
    "$TEST_SHELL_BIN" "$S14_PREFIX/sbin/psiphon-watchdogd" --once \
    >"$S14_ROOT/a54_wd.out" 2>"$S14_ROOT/a54_wd.err"
assert_rc "A-54: psiphon-watchdogd --once puts $PREFIX/bin on PATH for child" 0 "$?"
rm -rf "$S14_ROOT"

# ---------------------------------------------------------------------------
# A-55: fetch_trace() enforces --max-filesize 16384 and HTTP 200
# ---------------------------------------------------------------------------
printf '\n--- A-55: fetch_trace enforces --max-filesize 16384 and HTTP 200 ---\n'
make_s14_env
for _p in psiphon-supervisor psiphon-tunnel-core; do
    cat > "$S14_PREFIX/sbin/$_p" <<'EOF'
#!/bin/sh
trap 'exit 0' TERM INT
while :; do sleep 10 & wait $! 2>/dev/null || true; done
EOF
    chmod 755 "$S14_PREFIX/sbin/$_p"
done
"$S14_PREFIX/sbin/psiphon-supervisor" </dev/null >/dev/null 2>&1 &
_s14_sup=$!
"$S14_PREFIX/sbin/psiphon-tunnel-core" </dev/null >/dev/null 2>&1 &
_s14_cli=$!
printf '%s\n' "$_s14_sup" > "$S14_RUN/supervisor.pid"
printf '%s\n' "$_s14_cli" > "$S14_RUN/client.pid"
printf '1\n' > "$S14_RUN/generation"
_now=$(date +%s)
cat > "$S14_RUN/supervisor.state" <<EOF
state=running
restarts=0
last_exit=
backoff=5
started=$((_now - 300))
client_started=$((_now - 300))
updated=$((_now - 300))
EOF
cat > "$S14_ROOT/net_tcp" <<'EOF'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 0100007F:2A3A 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0000000000000000 100 0 0 10 0
EOF
cat > "$S14_ROOT/net_tcp6" <<'EOF'
  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
EOF
PSIPHON_NET_TCP_FILE="$S14_ROOT/net_tcp"
PSIPHON_NET_TCP6_FILE="$S14_ROOT/net_tcp6"
export PSIPHON_NET_TCP_FILE PSIPHON_NET_TCP6_FILE
s14_set WATCHDOG_PROFILE lite
s14_set BULK_TEST_MB 0
s14_set STARTUP_GRACE_SEC 1

S14_TRACE_LOG="$S14_ROOT/trace.args"
export S14_TRACE_LOG
cat > "$S14_MOCK/curl" <<'EOF'
#!/bin/sh
out=""
wfmt=""
url=""
maxfs=""
saw_socks=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -w) wfmt=$2; shift 2 ;;
        --max-filesize) maxfs=$2; shift 2 ;;
        --socks5-hostname) saw_socks=1; shift 2 ;;
        -D|--connect-timeout|--max-time|--proto|--proto-redir|--noproxy|-H|-b|-c|--data-raw|--data-urlencode)
            shift 2 ;;
        --) shift; [ "$#" -gt 0 ] && { url=$1; shift; } ;;
        -*) shift ;;
        *) url=$1; shift ;;
    esac
done
case "$url" in
    *generate_204*)
        [ -n "$out" ] && : > "$out"
        [ -n "$wfmt" ] && printf '204'
        exit 0 ;;
    *cdn-cgi/trace*)
        if [ "$saw_socks" != 1 ]; then
            [ -n "$out" ] && printf 'ip=203.0.113.1\nloc=US\n' > "$out"
            [ -n "$wfmt" ] && printf '200'
            exit 0
        fi
        printf 'maxfs=%s wfmt=%s\n' "$maxfs" "$wfmt" >> "$S14_TRACE_LOG"
        [ -n "$out" ] && printf 'ip=198.51.100.7\nloc=DE\n' > "$out"
        if [ "${S14_TRACE_MODE:-503}" = "oversize" ]; then
            [ -n "$wfmt" ] && printf '200'
            exit 63
        fi
        [ -n "$wfmt" ] && printf '%s' "${S14_TRACE_MODE:-503}"
        exit 0 ;;
esac
exit 0
EOF
chmod 755 "$S14_MOCK/curl"

# Case 1: HTTP 503 with valid-looking ip=/loc= body must NOT be treated as OK!
: > "$S14_TRACE_LOG"
S14_TRACE_MODE=503 PSIPHON_ROOT="$S14_ROOT" PATH="$S14_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S14_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S14_ROOT/a55_1.out" 2>"$S14_ROOT/a55_1.err"
_rc1=$?
assert_rc "A-55 case1: HTTP 503 on trace is inconclusive (rc 4), not OK (rc 0)" 4 "$_rc1"
assert_eq "A-55 case1: state is STARTING (inconclusive), not OK" "STARTING" \
    "$(kv_get "$S14_STATE/watchdog.state" state)"
assert_contains "A-55 case1: fetch_trace passes --max-filesize 16384" \
    "$(cat "$S14_TRACE_LOG")" "maxfs=16384"
assert_contains "A-55 case1: fetch_trace passes -w %{http_code}" \
    "$(cat "$S14_TRACE_LOG")" "wfmt=%{http_code}"

# Case 2: curl rc 63 (max-filesize exceeded) is rejected
S14_TRACE_MODE=oversize PSIPHON_ROOT="$S14_ROOT" PATH="$S14_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S14_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S14_ROOT/a55_2.out" 2>"$S14_ROOT/a55_2.err"
assert_rc "A-55 case2: trace curl rc 63 is inconclusive (rc 4)" 4 "$?"

# Case 3: HTTP 200 succeeds cleanly
S14_TRACE_MODE=200 PSIPHON_ROOT="$S14_ROOT" PATH="$S14_MOCK:$PATH" \
    "$TEST_SHELL_BIN" "$S14_PREFIX/sbin/psiphon-watchdog" --no-rotate \
    >"$S14_ROOT/a55_3.out" 2>"$S14_ROOT/a55_3.err"
assert_rc "A-55 case3: HTTP 200 trace succeeds (rc 0)" 0 "$?"
assert_eq "A-55 case3: state is OK" "OK" "$(kv_get "$S14_STATE/watchdog.state" state)"

kill -TERM "$_s14_sup" "$_s14_cli" 2>/dev/null || true
wait "$_s14_sup" "$_s14_cli" 2>/dev/null || true
rm -rf "$S14_ROOT"

finish_tests
