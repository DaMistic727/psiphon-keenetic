#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# P2-3 optional psiphon-probe (Go uTLS) integration test suite.
#
# Verifies:
# - Default PROBE_ENGINE=curl and PROBE_TLS_PROFILE=chrome
# - config schema and config set validation for PROBE_ENGINE and PROBE_TLS_PROFILE
# - Graceful fallback to curl scripts when PROBE_ENGINE=utls and psiphon-probe is absent
# - Watchdog 2.0 invokes psiphon-probe --kv when PROBE_ENGINE=utls and binary is present
# - psiphon check --service uses psiphon-probe when PROBE_ENGINE=utls and binary is present
# - psiphon probe status and psiphon probe diag subcommands
# - Service & watchdog remain 100% functional with zero psiphon-probe binary installed

set -u

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

setup_probe_case() {
    setup_watchdog_case
    settings_set WATCHDOG_PROFILE ai
    settings_set BULK_TEST_MB 0
    settings_set YOUTUBE_CHECK_INTERVAL_SEC 0
    settings_set GEMINI_CHECK_INTERVAL_SEC 0
    settings_set AISTUDIO_CHECK_INTERVAL_SEC 0
    curl_conf_set trace_ip=198.51.100.55
    curl_conf_set trace_loc=DE
    curl_conf_set google_gl=DE
    curl_conf_set 'gem_stream_body=["wrb.fr",null,"SWML_DESCRIPTION Berlin"]'
}

install_mock_probe() {
    _imp_bin="$PREFIX/sbin/psiphon-probe"
    cat > "$_imp_bin" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$ROOT/probe.calls"
_mode=""
_kv=0
while [ "\$#" -gt 0 ]; do
    case "\$1" in
        --version)
            printf 'psiphon-probe 0.4.0-mock (uTLS+HTTP/2, SOCKS5-only, tls-h2-only)\n'
            exit 0 ;;
        --mode) _mode="\$2"; shift 2 ;;
        --kv) _kv=1; shift ;;
        *) shift ;;
    esac
done
_forced_rc=\$(cat "$ROOT/probe.rc.\$_mode" 2>/dev/null || echo 0)
_forced_out=\$(cat "$ROOT/probe.out.\$_mode" 2>/dev/null || true)
if [ -n "\$_forced_out" ]; then
    printf '%s\n' "\$_forced_out"
    exit "\$_forced_rc"
fi
if [ "\$_kv" = 1 ]; then
    case "\$_mode" in
        youtube) printf 'verdict=ok detail=gl-DE gl=DE\n' ;;
        gemini) printf 'verdict=ok detail=gemini-ok\n' ;;
        aistudio) printf 'verdict=ok detail=http-200\n' ;;
        custom) printf 'verdict=ok detail=http-200\n' ;;
        *) printf 'verdict=ok detail=ok\n' ;;
    esac
else
    printf '{"ok":true,"mode":"%s","verdict":"ok","detail":"http-204-h2","http_code":204,"alpn":"h2","tls_profile":"chrome","browser_emulation":"tls-h2-only","exit_code":0}\n' "\$_mode"
fi
exit "\$_forced_rc"
EOF
    chmod 755 "$_imp_bin"
}

printf '\n--- config schema & validation for PROBE_ENGINE / PROBE_TLS_PROFILE ---\n'
setup_probe_case
run_cli config schema
assert_rc "config schema exits 0" 0 "$WD_RC"
assert_file_contains "schema includes PROBE_ENGINE" "$ROOT/out" "PROBE_ENGINE"
assert_file_contains "schema includes PROBE_TLS_PROFILE" "$ROOT/out" "PROBE_TLS_PROFILE"

run_cli config set PROBE_ENGINE invalid
assert_ne "config set rejects invalid PROBE_ENGINE" "0" "$WD_RC"
run_cli config set PROBE_TLS_PROFILE safari
assert_ne "config set rejects invalid PROBE_TLS_PROFILE" "0" "$WD_RC"
run_cli config set PROBE_ENGINE utls
assert_rc "config set PROBE_ENGINE=utls exits 0" 0 "$WD_RC"
run_cli config set PROBE_TLS_PROFILE firefox
assert_rc "config set PROBE_TLS_PROFILE=firefox exits 0" 0 "$WD_RC"

printf '\n--- graceful fallback to curl when psiphon-probe binary is absent ---\n'
rm -f "$PREFIX/sbin/psiphon-probe"
run_cli probe status
assert_rc "psiphon probe status exits 0 even without binary" 0 "$WD_RC"
assert_file_contains "probe status reports engine=utls" "$ROOT/out" "engine=utls"
assert_file_contains "probe status reports binary=absent" "$ROOT/out" "binary=absent"

run_watchdog --no-rotate
assert_rc "watchdog falls back cleanly to curl when psiphon-probe absent" 0 "$WD_RC"
assert_eq "state OK via curl fallback" "OK" "$(kv_get "$STATE_FILE" state)"
assert_file_contains "watchdog logs fallback warning" "$LOG_DIR/watchdog.log" "falling back to curl"

printf '\n--- psiphon-probe integration when binary is installed ---\n'
setup_probe_case
install_mock_probe
settings_set PROBE_ENGINE utls
settings_set PROBE_TLS_PROFILE firefox

run_cli probe status
assert_rc "probe status with binary installed exits 0" 0 "$WD_RC"
assert_file_contains "probe status reports binary=installed" "$ROOT/out" "binary=installed"
assert_file_contains "probe status reports mock version" "$ROOT/out" "0.4.0-mock"

run_cli probe diag
assert_rc "probe diag exits 0" 0 "$WD_RC"
assert_file_contains "probe diag outputs JSON with alpn h2" "$ROOT/out" '"alpn":"h2"'

rm -f "$ROOT/probe.calls"
run_watchdog --no-rotate
assert_rc "watchdog with PROBE_ENGINE=utls and installed binary exits 0" 0 "$WD_RC"
assert_file_contains "watchdog invoked psiphon-probe for youtube" "$ROOT/probe.calls" "--mode youtube"
assert_file_contains "watchdog invoked psiphon-probe for gemini" "$ROOT/probe.calls" "--mode gemini"
assert_file_contains "watchdog invoked psiphon-probe for aistudio" "$ROOT/probe.calls" "--mode aistudio"
assert_file_contains "watchdog passed firefox TLS profile" "$ROOT/probe.calls" "--profile firefox"
assert_file_contains "watchdog passed --kv mode" "$ROOT/probe.calls" "--kv"

# Verify refused verdict from psiphon-probe triggers BACKOFF
printf 'verdict=gemini-refused detail=error-1060\n' > "$ROOT/probe.out.gemini"
printf '1\n' > "$ROOT/probe.rc.gemini"
run_watchdog --no-rotate
assert_rc "psiphon-probe gemini-refused triggers BACKOFF" 1 "$WD_RC"
assert_eq "last_result is gemini-refused" "gemini-refused" "$(kv_get "$STATE_FILE" last_result)"

# Verify psiphon check --service gemini honors PROBE_ENGINE=utls
rm -f "$ROOT/probe.calls"
run_cli check --service gemini
assert_rc "psiphon check --service gemini returns probe rc 1" 1 "$WD_RC"
assert_file_contains "check --service gemini called psiphon-probe" "$ROOT/probe.calls" "--mode gemini"

# Switching back to PROBE_ENGINE=curl does NOT call psiphon-probe
rm -f "$ROOT/probe.calls"
settings_set PROBE_ENGINE curl
run_watchdog --no-rotate
assert_rc "PROBE_ENGINE=curl exits 0" 0 "$WD_RC"
if [ ! -e "$ROOT/probe.calls" ]; then
    pass "PROBE_ENGINE=curl never invokes psiphon-probe"
else
    fail "PROBE_ENGINE=curl never invokes psiphon-probe"
fi

finish_tests
