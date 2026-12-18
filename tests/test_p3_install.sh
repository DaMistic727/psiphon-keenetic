#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2012  # ls -A portable directory listing for assertions
# Coverage (Phase 3): install.sh fresh install with mocked release assets —
# defaults/latest, explicit --version/--region/--socks-port/--http-port/
# --no-watchdog, layout pointer/symlinks/modes, settings mode 600, service
# running, checksum mismatch/missing SHA256SUMS line abort, occupied SOCKS
# TCP/HTTP ports on TCP4/TCP6 fixtures, HTTP==SOCKS rejection, usage errors
# rc2 without changes, free-space failure via mocked df, missing curl/CA via
# restricted PATH + opkg mock, non-root failure via mocked id, --update
# without existing install.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

prefix_entries() {
    ls -A "$P3_PREFIX" 2>/dev/null | sort | tr '\n' ' '
}

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

grep_i() {
    grep -i -E -q -e "$1" 2>/dev/null
}

assert_usage_error() {
    _aue_desc=$1
    shift
    _aue_before=$(prefix_entries)
    p3_clear_mock_logs
    p3_run_install "$@"
    assert_rc "$_aue_desc: rc 2" 2 "$WD_RC"
    assert_eq "$_aue_desc: prefix unchanged" "$_aue_before" "$(prefix_entries)"
    assert_eq "$_aue_desc: no curl calls" "0" \
        "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
}

assert_fresh_aborted() {
    _afa_desc=$1
    _afa_before=$2
    assert_eq "$_afa_desc: prefix entries unchanged" "$_afa_before" "$(prefix_entries)"
    assert_path_gone "$_afa_desc: no current pointer" "$P3_CURRENT_FILE"
    assert_path_gone "$_afa_desc: no settings.conf" "$P3_SETTINGS"
    assert_path_gone "$_afa_desc: no bin/psiphon link" "$P3_PREFIX/bin/psiphon"
    assert_path_gone "$_afa_desc: no init link" "$P3_INIT"
    _afa_dirs=""
    if [ -d "$P3_LIB_DIR" ]; then
        _afa_dirs=$(ls -A "$P3_LIB_DIR" 2>/dev/null | tr '\n' ' ')
    fi
    assert_eq "$_afa_desc: no version directory" "" "$_afa_dirs"
    assert_path_gone "$_afa_desc: no supervisor pidfile" "$P3_RUN_DIR/supervisor.pid"
    p3_assert_no_temp_leftovers "$_afa_desc"
}

# ---------------------------------------------------------------------------
# 1. Usage errors rc 2 before modifying anything; --help
# ---------------------------------------------------------------------------
printf '\n--- install.sh usage errors and help ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0

assert_usage_error "unknown option" --bogus
assert_usage_error "missing --socks-port argument" --socks-port
assert_usage_error "missing --region argument" --region
assert_usage_error "missing --version argument" --version
assert_usage_error "port 0" --socks-port 0
assert_usage_error "port 65536" --socks-port 65536
assert_usage_error "port with leading zero" --socks-port 010810
assert_usage_error "non-numeric port" --socks-port abc
assert_usage_error "invalid HTTP port" --http-port 70000
assert_usage_error "invalid region DEU" --region DEU
assert_usage_error "invalid region D1" --region D1
assert_usage_error "invalid version slash" --version bad/version
assert_usage_error "same SOCKS and HTTP port" --socks-port 10810 --http-port 10810

_before=$(prefix_entries)
p3_clear_mock_logs
p3_run_install --help
assert_rc "--help exits 0" 0 "$WD_RC"
if combined_output | grep_i 'usage'; then
    pass "--help prints usage"
else
    fail "--help prints usage"
fi
assert_eq "--help makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_eq "--help leaves prefix unchanged" "$_before" "$(prefix_entries)"

# ---------------------------------------------------------------------------
# 2. Occupied listener ports fail before changes (TCP4, TCP6, HTTP port)
# ---------------------------------------------------------------------------
printf '\n--- install.sh occupied port checks ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
_before=$(prefix_entries)

p3_net_files_init
p3_seed_tcp4 0100007F 10810
p3_clear_mock_logs
p3_run_install --version 0.1.0
assert_rc "occupied SOCKS port (TCP4) exits 1" 1 "$WD_RC"
_comb=$(combined_output)
assert_contains "occupied TCP4 port error mentions port 10810" "$_comb" "10810"
assert_eq "occupied TCP4 port makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_fresh_aborted "occupied TCP4 port" "$_before"

p3_net_files_init
p3_seed_tcp6 00000000000000000000000000000000 10810
p3_clear_mock_logs
p3_run_install --version 0.1.0
assert_rc "occupied SOCKS port (TCP6) exits 1" 1 "$WD_RC"
_comb=$(combined_output)
assert_contains "occupied TCP6 port error mentions port 10810" "$_comb" "10810"
assert_eq "occupied TCP6 port makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_fresh_aborted "occupied TCP6 port" "$_before"

p3_net_files_init
p3_seed_tcp4 0100007F 18080
p3_clear_mock_logs
p3_run_install --version 0.1.0 --socks-port 10820 --http-port 18080
assert_rc "occupied HTTP port exits 1" 1 "$WD_RC"
_comb=$(combined_output)
assert_contains "occupied HTTP port error mentions port 18080" "$_comb" "18080"
assert_fresh_aborted "occupied HTTP port" "$_before"

# ---------------------------------------------------------------------------
# 3. Fresh install via piped stdin (latest version resolution), defaults
# ---------------------------------------------------------------------------
printf '\n--- install.sh fresh install defaults via piped script ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
p3_clear_mock_logs
p3_run_install_piped
assert_rc "fresh piped install exits 0" 0 "$WD_RC"
_out=$(cat "$ROOT/out")
assert_contains "fresh piped install reports installed version/arch" "$_out" \
    "installed psiphon-keenetic 0.2.0 (aarch64)"
assert_file_contains "latest VERSION was fetched" "$P3_MOCKCONF/curl.log" \
    "/latest/download/VERSION"
assert_file_contains "requested aarch64 archive was downloaded" "$P3_MOCKCONF/curl.log" \
    "/download/v0.2.0/psiphon-keenetic-0.2.0-aarch64.tar.gz"
assert_file_contains "archive SHA256SUMS was downloaded" "$P3_MOCKCONF/curl.log" \
    "/download/v0.2.0/SHA256SUMS"
p3_assert_current_version "fresh default" 0.2.0
p3_assert_active_layout "fresh default" 0.2.0
p3_assert_installed_links "fresh default" 0.2.0
assert_eq "fresh default: only active version dir remains" "0.2.0 current " \
    "$(p3_lib_entries)"
assert_file_contains "fresh default: manifest ARCH=aarch64" \
    "$P3_LIB_DIR/0.2.0/manifest" "ARCH=aarch64"
if [ -f "$P3_SETTINGS" ] && [ ! -L "$P3_SETTINGS" ]; then
    pass "fresh default: settings.conf is a real file"
else
    fail "fresh default: settings.conf is a real file"
fi
assert_file_mode "fresh default: settings.conf mode 600" "$P3_SETTINGS" "-rw-------"
assert_file_contains "fresh default: EGRESS_REGION default empty" \
    "$P3_SETTINGS" 'EGRESS_REGION=""'
assert_file_contains "fresh default: SOCKS_PORT default 10810" \
    "$P3_SETTINGS" "SOCKS_PORT=10810"
assert_file_contains "fresh default: HTTP_ENABLED default 0" \
    "$P3_SETTINGS" "HTTP_ENABLED=0"
assert_file_contains "fresh default: HTTP_PORT default 8080" \
    "$P3_SETTINGS" "HTTP_PORT=8080"
assert_file_contains "fresh default: WATCHDOG_ENABLED default 1" \
    "$P3_SETTINGS" "WATCHDOG_ENABLED=1"
if [ -d "$P3_DATA_DIR" ] && [ ! -L "$P3_DATA_DIR" ]; then
    pass "fresh default: data dir is a real directory"
else
    fail "fresh default: data dir is a real directory"
fi
assert_file_mode "fresh default: data dir mode 700" "$P3_DATA_DIR" "drwx------"
assert_file_exists "fresh default: generated psiphon.config exists" "$P3_CONFIG"
assert_service_running "fresh default"
p3_assert_no_temp_leftovers "fresh default"

# ---------------------------------------------------------------------------
# 4. Fresh install flags: --version (leading v), --region, ports, --no-watchdog
# ---------------------------------------------------------------------------
printf '\n--- install.sh explicit version and config flags ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
p3_clear_mock_logs
p3_run_install --version v0.1.0 --region de --socks-port 10820 \
    --http-port 18080 --no-watchdog
assert_rc "flags install exits 0" 0 "$WD_RC"
_out=$(cat "$ROOT/out")
assert_contains "flags install reports requested 0.1.0 (leading v stripped)" \
    "$_out" "installed psiphon-keenetic 0.1.0 (aarch64)"
assert_file_contains "flags install downloaded 0.1.0 archive, not latest 0.2.0" \
    "$P3_MOCKCONF/curl.log" "/download/v0.1.0/psiphon-keenetic-0.1.0-aarch64.tar.gz"
assert_eq "flags install fetched no latest VERSION" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "/latest/download/VERSION")"
p3_assert_current_version "flags install" 0.1.0
p3_assert_active_layout "flags install" 0.1.0
p3_assert_installed_links "flags install" 0.1.0
assert_eq "flags install: only active version dir remains" "0.1.0 current " \
    "$(p3_lib_entries)"
assert_file_mode "flags install: settings.conf mode 600" "$P3_SETTINGS" "-rw-------"
assert_file_contains "flags install: region normalized and quoted DE" \
    "$P3_SETTINGS" 'EGRESS_REGION="DE"'
assert_file_contains "flags install: SOCKS_PORT=10820" \
    "$P3_SETTINGS" "SOCKS_PORT=10820"
assert_file_contains "flags install: HTTP_ENABLED=1" \
    "$P3_SETTINGS" "HTTP_ENABLED=1"
assert_file_contains "flags install: HTTP_PORT=18080" \
    "$P3_SETTINGS" "HTTP_PORT=18080"
assert_file_contains "flags install: WATCHDOG_ENABLED=0" \
    "$P3_SETTINGS" "WATCHDOG_ENABLED=0"
assert_file_mode "flags install: data dir mode 700" "$P3_DATA_DIR" "drwx------"
assert_service_running "flags install"
assert_path_gone "flags install: watchdogd not started when disabled" \
    "$P3_RUN_DIR/watchdogd.pid"
p3_assert_no_temp_leftovers "flags install"

# ---------------------------------------------------------------------------
# 5. Checksum mismatch and missing SHA256SUMS line abort without changes
# ---------------------------------------------------------------------------
printf '\n--- install.sh checksum verification failures ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
_before=$(prefix_entries)
printf 'corrupted-archive-bytes\n' > \
    "$P3_RELEASE_DIR/v0.1.0/psiphon-keenetic-0.1.0-aarch64.tar.gz"
p3_clear_mock_logs
p3_run_install --version 0.1.0
assert_rc "checksum mismatch exits 1" 1 "$WD_RC"
_comb=$(combined_output)
if printf '%s\n' "$_comb" | grep_i 'checksum|sha256|mismatch|hash'; then
    pass "checksum mismatch reports checksum/hash error"
else
    fail "checksum mismatch reports checksum/hash error"
fi
assert_fresh_aborted "checksum mismatch" "$_before"
assert_file_exists "checksum mismatch downloaded SHA256SUMS" \
    "$P3_MOCKCONF/curl.log"

# Missing SHA256SUMS line for the archive.
p3_make_release 0.1.0 working
awk '$2 != "psiphon-keenetic-0.1.0-aarch64.tar.gz"' \
    "$P3_RELEASE_DIR/v0.1.0/SHA256SUMS" > "$P3_RELEASE_DIR/v0.1.0/SHA256SUMS.tmp"
mv -f "$P3_RELEASE_DIR/v0.1.0/SHA256SUMS.tmp" "$P3_RELEASE_DIR/v0.1.0/SHA256SUMS"
p3_clear_mock_logs
p3_run_install --version 0.1.0
assert_rc "missing SHA256SUMS archive line exits 1" 1 "$WD_RC"
assert_fresh_aborted "missing SHA256SUMS line" "$_before"

# ---------------------------------------------------------------------------
# 6. Free-space check via mocked df (threshold 51200 KB)
# ---------------------------------------------------------------------------
printf '\n--- install.sh free-space check via mocked df ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
_before=$(prefix_entries)
p3_conf_set df_avail 51199
p3_clear_mock_logs
p3_run_install --version 0.1.0
assert_rc "low free space exits 1" 1 "$WD_RC"
_comb=$(combined_output)
if printf '%s\n' "$_comb" | grep_i 'space|disk|df'; then
    pass "low free space reports disk space error"
else
    fail "low free space reports disk space error"
fi
assert_file_contains "free-space check invokes df -Pk" "$P3_MOCKCONF/df.log" "-Pk"
assert_file_contains "free-space check queries PREFIX" "$P3_MOCKCONF/df.log" "$P3_PREFIX"
assert_eq "low free space fails before download" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_fresh_aborted "low free space" "$_before"

# Exactly 51200 KB passes the free-space check (reaches checksum failure).
p3_conf_set df_avail 51200
printf 'corrupted-archive-bytes\n' > \
    "$P3_RELEASE_DIR/v0.1.0/psiphon-keenetic-0.1.0-aarch64.tar.gz"
p3_clear_mock_logs
p3_run_install --version 0.1.0
assert_rc "threshold 51200 KB proceeds past space check (fails later checksum)" 1 "$WD_RC"
if [ "$(count_in_file "$P3_MOCKCONF/curl.log" "psiphon-keenetic-0.1.0-aarch64.tar.gz")" -ge 1 ]; then
    pass "51200 KB available is accepted as sufficient"
else
    fail "51200 KB available is accepted as sufficient"
fi

# ---------------------------------------------------------------------------
# 7. Missing curl / CA prerequisites via PATH/opkg mock
# ---------------------------------------------------------------------------
printf '\n--- install.sh missing curl and opkg fallback attempt ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
_before=$(prefix_entries)
p3_clear_mock_logs
_old_path=$PATH
PATH="$P3_MOCKBIN:$P3_SYSTEM_ALLOWED"
export PATH
p3_run_install --version 0.1.0
PATH=$_old_path
export PATH
assert_rc "missing curl (after opkg attempt) exits 1" 1 "$WD_RC"
_comb=$(combined_output)
if printf '%s\n' "$_comb" | grep_i 'curl'; then
    pass "missing curl error mentions curl"
else
    fail "missing curl error mentions curl"
fi
assert_file_contains "missing curl attempts opkg update" "$P3_MOCKCONF/opkg.log" \
    "args=update"
assert_file_contains "missing curl attempts opkg install curl ca-certificates" \
    "$P3_MOCKCONF/opkg.log" "ca-certificates"
assert_file_contains "opkg install log includes curl" "$P3_MOCKCONF/opkg.log" "curl"
assert_eq "missing curl makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_fresh_aborted "missing curl" "$_before"

printf '\n--- install.sh missing CA bundle ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
p3_fixture_ca_disable
_before=$(prefix_entries)
if [ ! -r /etc/ssl/certs/ca-certificates.crt ]; then
    p3_clear_mock_logs
    p3_run_install --version 0.1.0
    assert_rc "missing CA bundle exits 1" 1 "$WD_RC"
    _comb=$(combined_output)
    if printf '%s\n' "$_comb" | grep_i 'ca|certificate|ssl'; then
        pass "missing CA error mentions CA/certificate"
    else
        fail "missing CA error mentions CA/certificate"
    fi
    assert_file_contains "missing CA attempts opkg update" "$P3_MOCKCONF/opkg.log" \
        "args=update"
    assert_file_contains "missing CA attempts opkg install curl ca-certificates" \
        "$P3_MOCKCONF/opkg.log" "ca-certificates"
    assert_eq "missing CA makes no curl calls" "0" \
        "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
    assert_fresh_aborted "missing CA" "$_before"
else
    printf 'note: system CA bundle exists; skipping missing-CA isolation\n'
fi

# ---------------------------------------------------------------------------
# 8. Non-root check via mocked id when PSIPHON_ROOT is unset
# ---------------------------------------------------------------------------
printf '\n--- install.sh non-root failure via mocked id ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
p3_conf_set id_u 1
p3_clear_mock_logs
_before=$(prefix_entries)
(
    unset PSIPHON_ROOT
    PATH="$P3_MOCKBIN:$P3_SYSTEM_ALLOWED"
    export PATH
    exec "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.1.0 < /dev/null
) > "$ROOT/out" 2> "$ROOT/err"
WD_RC=$?
assert_rc "non-root install without PSIPHON_ROOT exits 1" 1 "$WD_RC"
_comb=$(combined_output)
if printf '%s\n' "$_comb" | grep_i 'root'; then
    pass "non-root error mentions root"
else
    fail "non-root error mentions root"
fi
assert_file_contains "root check invokes id -u" "$P3_MOCKCONF/id.log" "-u"
assert_eq "non-root attempt makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_fresh_aborted "non-root" "$_before"

# ---------------------------------------------------------------------------
# 9. --update requires an existing install
# ---------------------------------------------------------------------------
printf '\n--- install.sh --update without existing install ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
_before=$(prefix_entries)
p3_clear_mock_logs
p3_run_install --update --version 0.1.0
assert_rc "--update without existing install exits 1" 1 "$WD_RC"
assert_eq "--update without existing install makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
assert_fresh_aborted "--update without existing install" "$_before"

finish_tests
