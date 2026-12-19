#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (v0.1.1): interactive installer through a real controlling pty with
# the script piped on stdin (curl | sh): four numbered English steps, clean
# per-step /dev/tty reads, summary before install, defaults, validation loops,
# and EOF abort (no default fallback / no answer shifting into the next step).

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

if ! command -v python3 >/dev/null 2>&1; then
    printf 'SKIP: python3 not available; pty interactive installer tests not run\n'
    finish_tests
fi

run_tty_install() {
    _rti_case=$1
    shift
    unset PSIPHON_NONINTERACTIVE
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        python3 "$TESTS_DIR/tty_drive.py" \
        --answers "$ROOT/answers" \
        --stdin-file "$REPO_DIR/install.sh" \
        --tty-out "$ROOT/tty.out" \
        --stdout "$ROOT/out" \
        --stderr "$ROOT/err" \
        --timeout 60 -- \
        "$TEST_SHELL_BIN" -s -- --version 0.1.1
    WD_RC=$?
    return 0
}

assert_no_glued_prompts() {
    _angp_tty=$ROOT/tty.out
    assert_file_not_contains "$1: Step 1 prompt is not glued to Step 2" \
        "$_angp_tty" "Exit region [auto]: Step 2/4"
    assert_file_not_contains "$1: Step 2 prompt is not glued to Step 3" \
        "$_angp_tty" "Local SOCKS5 port [10810]: Step 3/4"
    assert_file_not_contains "$1: Step 3 prompt is not glued to Step 4" \
        "$_angp_tty" "Local HTTP proxy port [disabled]: Step 4/4"
}

# ---------------------------------------------------------------------------
# 1. Custom answers: DE / 10820 / 18080 / n
# ---------------------------------------------------------------------------
printf '\n--- interactive piped install: custom answers ---\n'
p3_root_new
p3_make_release 0.1.1 working
p3_set_latest 0.1.1
cat > "$ROOT/answers" <<'EOF'
DE
10820
18080
n
EOF
run_tty_install custom
assert_rc "custom interactive install exits 0" 0 "$WD_RC"
assert_file_contains "tty shows Step 1/4 header" "$ROOT/tty.out" "Step 1/4: Exit region"
assert_file_contains "tty shows Step 2/4 header" "$ROOT/tty.out" "Step 2/4: Local SOCKS5 port"
assert_file_contains "tty shows Step 3/4 header" "$ROOT/tty.out" "Step 3/4: Local HTTP proxy"
assert_file_contains "tty shows Step 4/4 header" "$ROOT/tty.out" "Step 4/4: Watchdog"
assert_file_contains "Step 1 explains region format" "$ROOT/tty.out" \
    "two-letter country code such as DE, NL or US, or 'auto' for automatic"
assert_file_contains "Step 1 shows [auto] default" "$ROOT/tty.out" "Exit region [auto]:"
assert_file_contains "Step 2 explains loopback-only SOCKS5" "$ROOT/tty.out" \
    "SOCKS5 on 127.0.0.1 only"
assert_file_contains "Step 2 shows [10810] default" "$ROOT/tty.out" \
    "Local SOCKS5 port [10810]:"
assert_file_contains "Step 3 explains optional loopback HTTP proxy" "$ROOT/tty.out" \
    "Optional HTTP proxy on 127.0.0.1 only"
assert_file_contains "Step 3 shows [disabled] default" "$ROOT/tty.out" \
    "Local HTTP proxy port [disabled]:"
assert_file_contains "Step 4 explains watchdog behavior" "$ROOT/tty.out" \
    "checks the tunnel and rotates the exit IP when it fails"
assert_file_contains "Step 4 shows [Y/n] default" "$ROOT/tty.out" \
    "Enable watchdog? [Y/n]:"
assert_no_glued_prompts custom
assert_file_contains "summary printed before install" "$ROOT/out" "Installation summary:"
assert_file_contains "summary Region DE" "$ROOT/out" "Region   : DE"
assert_file_contains "summary SOCKS5 10820" "$ROOT/out" "SOCKS5   : 127.0.0.1:10820"
assert_file_contains "summary HTTP 18080" "$ROOT/out" "HTTP     : 127.0.0.1:18080"
assert_file_contains "summary Watchdog disabled" "$ROOT/out" "Watchdog : disabled"
assert_file_contains "install completed" "$ROOT/out" "installed psiphon-keenetic 0.1.1 (aarch64)"
assert_eq "EGRESS_REGION DE installed" '"DE"' "$(p3_settings_value EGRESS_REGION)"
assert_eq "SOCKS_PORT 10820 installed" "10820" "$(p3_settings_value SOCKS_PORT)"
assert_eq "HTTP_ENABLED 1 installed" "1" "$(p3_settings_value HTTP_ENABLED)"
assert_eq "HTTP_PORT 18080 installed" "18080" "$(p3_settings_value HTTP_PORT)"
assert_eq "WATCHDOG_ENABLED 0 installed" "0" "$(p3_settings_value WATCHDOG_ENABLED)"
p3_stop_service

# ---------------------------------------------------------------------------
# 2. All defaults: [auto] / [10810] / [disabled] / [Y]
# ---------------------------------------------------------------------------
printf '\n--- interactive piped install: defaults with empty answers ---\n'
p3_root_new
p3_make_release 0.1.1 working
p3_set_latest 0.1.1
printf '\n\n\n\n' > "$ROOT/answers"
run_tty_install defaults
assert_rc "default interactive install exits 0" 0 "$WD_RC"
assert_file_contains "defaults: all four step headers shown" "$ROOT/tty.out" "Step 4/4: Watchdog"
assert_no_glued_prompts defaults
assert_file_contains "defaults summary Region auto" "$ROOT/out" "Region   : auto"
assert_file_contains "defaults summary SOCKS5 10810" "$ROOT/out" "SOCKS5   : 127.0.0.1:10810"
assert_file_contains "defaults summary HTTP disabled" "$ROOT/out" "HTTP     : disabled"
assert_file_contains "defaults summary Watchdog enabled" "$ROOT/out" "Watchdog : enabled"
assert_eq "default EGRESS_REGION empty" '""' "$(p3_settings_value EGRESS_REGION)"
assert_eq "default SOCKS_PORT 10810" "10810" "$(p3_settings_value SOCKS_PORT)"
assert_eq "default HTTP_ENABLED 0" "0" "$(p3_settings_value HTTP_ENABLED)"
assert_eq "default HTTP_PORT 8080" "8080" "$(p3_settings_value HTTP_PORT)"
assert_eq "default WATCHDOG_ENABLED 1" "1" "$(p3_settings_value WATCHDOG_ENABLED)"
p3_stop_service

# ---------------------------------------------------------------------------
# 3. Invalid answers are re-asked on the same step without shifting later ones
# ---------------------------------------------------------------------------
printf '\n--- interactive piped install: validation loops ---\n'
p3_root_new
p3_make_release 0.1.1 working
p3_set_latest 0.1.1
cat > "$ROOT/answers" <<'EOF'
Germany
DE
99999


maybe
n
EOF
run_tty_install invalid
assert_rc "interactive install with re-asks exits 0" 0 "$WD_RC"
assert_file_contains "invalid region is reported" "$ROOT/tty.out" "Invalid region 'Germany'"
assert_file_contains "invalid SOCKS5 port is reported" "$ROOT/tty.out" "Invalid port '99999'"
assert_file_contains "invalid watchdog answer is reported" "$ROOT/tty.out" "Please answer yes or no."
assert_file_contains "re-asked summary Region DE" "$ROOT/out" "Region   : DE"
assert_file_contains "re-asked summary SOCKS5 default 10810" "$ROOT/out" \
    "SOCKS5   : 127.0.0.1:10810"
assert_file_contains "re-asked summary HTTP disabled" "$ROOT/out" "HTTP     : disabled"
assert_file_contains "re-asked summary Watchdog disabled" "$ROOT/out" "Watchdog : disabled"
assert_eq "re-ask final EGRESS_REGION DE" '"DE"' "$(p3_settings_value EGRESS_REGION)"
assert_eq "re-ask final SOCKS_PORT 10810" "10810" "$(p3_settings_value SOCKS_PORT)"
assert_eq "re-ask final HTTP_ENABLED 0" "0" "$(p3_settings_value HTTP_ENABLED)"
assert_eq "re-ask final WATCHDOG_ENABLED 0" "0" "$(p3_settings_value WATCHDOG_ENABLED)"
p3_stop_service

# ---------------------------------------------------------------------------
# 4. EOF (Ctrl-D) at Step 2 aborts cleanly, never falls back to defaults
# ---------------------------------------------------------------------------
printf '\n--- interactive piped install: EOF aborts without shifting input ---\n'
p3_root_new
p3_make_release 0.1.1 working
p3_set_latest 0.1.1
printf 'auto\n@EOF@\n' > "$ROOT/answers"
run_tty_install eof
assert_rc "EOF during interactive input exits 1" 1 "$WD_RC"
assert_file_contains "EOF case reached Step 1" "$ROOT/tty.out" "Step 1/4: Exit region"
assert_file_contains "EOF case reached Step 2 prompt" "$ROOT/tty.out" \
    "Local SOCKS5 port [10810]:"
assert_file_not_contains "EOF case did not advance to Step 3" "$ROOT/tty.out" \
    "Step 3/4: Local HTTP proxy"
assert_file_contains "EOF case reports closed input" "$ROOT/err" \
    "input closed while waiting for an interactive answer; aborting"
assert_file_not_contains "EOF case printed no installation summary" "$ROOT/out" \
    "Installation summary:"
assert_file_not_contains "EOF case did not install" "$ROOT/out" \
    "installed psiphon-keenetic"
assert_path_gone "EOF case left no current pointer" "$P3_CURRENT_FILE"
assert_path_gone "EOF case left no settings.conf" "$P3_SETTINGS"
assert_path_gone "EOF case left no /opt/bin/psiphon link" "$P3_CLI"
p3_stop_service

finish_tests
