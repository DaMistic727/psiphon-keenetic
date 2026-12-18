#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (Phase 3): psiphon doctor strictly local diagnostics — normal
# installed root has no FAIL (service stopped + free port OK), missing curl/CA
# FAIL, old clock FAIL, low disk FAIL, busy loopback / wildcard ports FAIL,
# broken link/current FAIL, proxy env WARN + rc0, mocked ps xray/sing-box
# WARN + rc0, no curl/core calls, no file modifications.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

grep_i() {
    grep -i -E -q -e "$1" 2>/dev/null
}

fail_lines() {
    awk '/^FAIL/ { n++ } END { print n + 0 }' "$1" 2>/dev/null
}

warn_lines() {
    awk '/^WARN/ { n++ } END { print n + 0 }' "$1" 2>/dev/null
}

ok_lines() {
    awk '/^OK  / { n++ } END { print n + 0 }' "$1" 2>/dev/null
}

prefix_tree() {
    find "$P3_PREFIX" 2>/dev/null | sort | tr '\n' ' '
}

start_service_for_doctor() {
    PSIPHON_ROOT="$ROOT" "$TEST_SHELL_BIN" "$P3_INIT" start >/dev/null 2>&1 || true
    wait_for_file "$P3_RUN_DIR/supervisor.pid" 100 || true
    wait_for_file "$P3_RUN_DIR/client.pid" 100 || true
    wait_for_pattern "$P3_RUN_DIR/supervisor.state" "state=running" 100 || true
}

stop_service_and_wait() {
    _ssw_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _ssw_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    _ssw_wd=$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")
    p3_stop_service
    [ -z "$_ssw_sup" ] || wait_pid_gone "$_ssw_sup" 80 || true
    [ -z "$_ssw_cli" ] || wait_pid_gone "$_ssw_cli" 80 || true
    [ -z "$_ssw_wd" ] || wait_pid_gone "$_ssw_wd" 80 || true
}

assert_no_fail_output() {
    _anfo_desc=$1
    _anfo_fails=$(fail_lines "$ROOT/out")
    assert_eq "$_anfo_desc: no FAIL findings" "0" "$_anfo_fails"
}

assert_has_fail_output() {
    _ahfo_desc=$1
    _ahfo_n=$(awk '/^FAIL/ { n++ } END { print n + 0 }' "$ROOT/out" 2>/dev/null)
    if [ "$_ahfo_n" -ge 1 ]; then
        pass "$_ahfo_desc: reports at least one FAIL finding"
    else
        fail "$_ahfo_desc: reports at least one FAIL finding (output: $(head -n 5 "$ROOT/out" 2>/dev/null | tr '\n' ' '))"
    fi
}

# ---------------------------------------------------------------------------
# Setup installed root and stop service for baseline doctor
# ---------------------------------------------------------------------------
printf '\n--- doctor baseline (installed root, service stopped) ---\n'
p3_reset_installed_root
assert_rc "baseline install for doctor exits 0" 0 "$WD_RC"
assert_service_running "doctor baseline"
_boot_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_boot_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
_boot_wd=$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")
stop_service_and_wait
[ -z "$_boot_sup" ] || wait_pid_gone "$_boot_sup" 80 || true
[ -z "$_boot_cli" ] || wait_pid_gone "$_boot_cli" 80 || true
[ -z "$_boot_wd" ] || wait_pid_gone "$_boot_wd" 80 || true
assert_service_stopped "doctor baseline"
p3_net_files_init
p3_conf_set ps_output_file "$P3_MOCKCONF/ps.default"

_tree_before=$(prefix_tree)
cp "$P3_SETTINGS" "$ROOT/doctor-settings.before"
cp "$P3_CURRENT_FILE" "$ROOT/doctor-current.before"
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor baseline exits 0" 0 "$WD_RC"
assert_no_fail_output "doctor baseline"
if [ "$(ok_lines "$ROOT/out")" -ge 1 ]; then
    pass "doctor baseline prints OK findings"
else
    fail "doctor baseline prints OK findings"
fi
assert_eq "doctor baseline makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_eq "doctor baseline invokes no core/client" "0" \
    "$(count_in_file "$P3_MOCKCONF/core.log" "invoked")"
assert_eq "doctor baseline does not modify prefix tree" "$_tree_before" "$(prefix_tree)"
assert_files_equal "doctor baseline does not modify settings.conf" \
    "$ROOT/doctor-settings.before" "$P3_SETTINGS"
assert_files_equal "doctor baseline does not modify current pointer" \
    "$ROOT/doctor-current.before" "$P3_CURRENT_FILE"

# ---------------------------------------------------------------------------
# 1. Missing curl / CA => FAIL
# ---------------------------------------------------------------------------
printf '\n--- doctor missing curl / CA ---\n'
_old_path=$PATH
PATH="$P3_MOCKBIN:$P3_SYSTEM_ALLOWED"
export PATH
p3_clear_mock_logs
p3_run_cli doctor
PATH=$_old_path
export PATH
assert_rc "doctor missing curl exits 1" 1 "$WD_RC"
assert_has_fail_output "doctor missing curl"
if combined_output | grep_i 'curl'; then
    pass "doctor missing curl FAIL mentions curl"
else
    fail "doctor missing curl FAIL mentions curl"
fi
assert_eq "doctor missing curl makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"

if [ ! -r /etc/ssl/certs/ca-certificates.crt ]; then
    p3_fixture_ca_disable
    p3_clear_mock_logs
    p3_run_cli doctor
    p3_fixture_ca_enable
    assert_rc "doctor missing CA exits 1" 1 "$WD_RC"
    assert_has_fail_output "doctor missing CA"
    if combined_output | grep_i 'ca|certificate|ssl'; then
        pass "doctor missing CA FAIL mentions CA/certificate"
    else
        fail "doctor missing CA FAIL mentions CA/certificate"
    fi
else
    printf 'note: system CA bundle exists; skipping missing-CA doctor isolation\n'
fi

# ---------------------------------------------------------------------------
# 2. Old clock => FAIL; low disk => FAIL
# ---------------------------------------------------------------------------
printf '\n--- doctor clock and free-space checks ---\n'
p3_conf_set date_epoch 1500000000
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor old clock exits 1" 1 "$WD_RC"
assert_has_fail_output "doctor old clock"
assert_file_contains "doctor clock check calls date +%s" \
    "$P3_MOCKCONF/date.log" "+%s"
assert_eq "doctor old clock makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
p3_conf_unset date_epoch

p3_conf_set df_avail 1024
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor low disk exits 1" 1 "$WD_RC"
assert_has_fail_output "doctor low disk"
assert_file_contains "doctor free-space check invokes df -Pk" \
    "$P3_MOCKCONF/df.log" "-Pk"
p3_conf_set df_avail 1048576

# ---------------------------------------------------------------------------
# 3. Ports: stopped+loopback FAIL busy; running+loopback OK; wildcard FAIL
# ---------------------------------------------------------------------------
printf '\n--- doctor port checks ---\n'
p3_net_files_init
p3_seed_tcp4 0100007F 10810
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor stopped + loopback listener exits 1" 1 "$WD_RC"
assert_has_fail_output "doctor busy loopback listener"
if combined_output | grep_i '10810|busy|other process'; then
    pass "doctor busy port FAIL mentions port/busy detail"
else
    fail "doctor busy port FAIL mentions port/busy detail"
fi
assert_eq "doctor busy port makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"

p3_net_files_init
p3_seed_tcp6 00000000000000000000000000000000 10810
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor stopped + TCP6 wildcard listener exits 1" 1 "$WD_RC"
assert_has_fail_output "doctor TCP6 wildcard listener"
p3_net_files_init

start_service_for_doctor
assert_service_running "doctor service running"
_expect_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
p3_seed_tcp4 0100007F 10810
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor running + loopback listener exits 0" 0 "$WD_RC"
assert_no_fail_output "doctor running loopback"
assert_eq "doctor running loopback makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_eq "doctor running does not invoke core/client" "0" \
    "$(count_in_file "$P3_MOCKCONF/core.log" "invoked")"
assert_eq "doctor running does not restart supervisor" "$_expect_sup" \
    "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"

p3_seed_tcp4 00000000 10810
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor running + wildcard listener exits 1" 1 "$WD_RC"
assert_has_fail_output "doctor wildcard listener"
if combined_output | grep_i 'wildcard|non-loopback|10810'; then
    pass "doctor wildcard FAIL mentions listener detail"
else
    fail "doctor wildcard FAIL mentions listener detail"
fi

stop_service_and_wait
assert_service_stopped "doctor service stopped after port tests"
p3_net_files_init

# ---------------------------------------------------------------------------
# 4. Broken link / broken current => FAIL
# ---------------------------------------------------------------------------
printf '\n--- doctor broken layout link and current pointer ---\n'
rm -f "$P3_PREFIX/sbin/psiphon-run"
ln -s "$P3_LIB_DIR/0.1.0/sbin/does-not-exist" "$P3_PREFIX/sbin/psiphon-run"
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor broken stable link exits 1" 1 "$WD_RC"
assert_has_fail_output "doctor broken link"
rm -f "$P3_PREFIX/sbin/psiphon-run"
ln -s "$P3_LIB_DIR/0.1.0/sbin/psiphon-run" "$P3_PREFIX/sbin/psiphon-run"
assert_symlink_to "doctor test restored psiphon-run link" \
    "$P3_PREFIX/sbin/psiphon-run" "$P3_LIB_DIR/0.1.0/sbin/psiphon-run"

printf '9.9.9\n' > "$P3_CURRENT_FILE"
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor broken current version exits 1" 1 "$WD_RC"
assert_has_fail_output "doctor broken current"
printf '0.1.0\n' > "$P3_CURRENT_FILE"
chmod 644 "$P3_CURRENT_FILE"

# ---------------------------------------------------------------------------
# 5. Proxy env WARN + exit 0; mocked ps xray/sing-box WARN + exit 0
# ---------------------------------------------------------------------------
printf '\n--- doctor proxy environment and transparent-proxy process warnings ---\n'
export HTTP_PROXY="http://127.0.0.1:3128"
export HTTPS_PROXY="http://127.0.0.1:3128"
export ALL_PROXY="socks5://127.0.0.1:1080"
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor with proxy env still exits 0" 0 "$WD_RC"
assert_no_fail_output "doctor proxy env"
if [ "$(warn_lines "$ROOT/out")" -ge 1 ]; then
    pass "doctor proxy env prints WARN"
else
    fail "doctor proxy env prints WARN"
fi
if combined_output | grep -E -q 'HTTP_PROXY|HTTPS_PROXY|ALL_PROXY'; then
    pass "doctor proxy env WARN lists proxy variables"
else
    fail "doctor proxy env WARN lists proxy variables"
fi
assert_eq "doctor proxy env makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_eq "doctor proxy env invokes no core/client" "0" \
    "$(count_in_file "$P3_MOCKCONF/core.log" "invoked")"
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy

{
    printf 'PID USER TIME COMMAND\n'
    printf '100 root 0:00 xray run -c /opt/etc/xray/config.json\n'
    printf '200 root 0:00 sing-box run -c /opt/etc/sing-box/config.json\n'
} > "$ROOT/ps-proxies.txt"
p3_conf_set ps_output_file "$ROOT/ps-proxies.txt"
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor with xray/sing-box in ps still exits 0" 0 "$WD_RC"
assert_no_fail_output "doctor ps proxy processes"
if [ "$(warn_lines "$ROOT/out")" -ge 1 ]; then
    pass "doctor xray/sing-box ps output prints WARN"
else
    fail "doctor xray/sing-box ps output prints WARN"
fi
if combined_output | grep -E -i -q '(^WARN.*(xray|sing-box))|transparent|exclude'; then
    pass "doctor ps WARN mentions proxy process or transparent interception"
else
    fail "doctor ps WARN mentions proxy process or transparent interception"
fi
assert_file_contains "doctor invoked mocked ps" "$P3_MOCKCONF/ps.log" "args="
assert_eq "doctor ps warning makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_eq "doctor ps warning invokes no core/client" "0" \
    "$(count_in_file "$P3_MOCKCONF/core.log" "invoked")"
p3_conf_set ps_output_file "$P3_MOCKCONF/ps.default"

finish_tests
