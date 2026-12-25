#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (P0.2 Listener preflight):
# - SOCKS5 and HTTP port preflight in S99psiphon start/restart and install.sh
# - IPv4 loopback (LE/BE), IPv4 wildcard (0.0.0.0), IPv6 wildcard (::),
#   IPv4-mapped IPv6 (::ffff:127.0.0.1 / ::ffff:0.0.0.0 LE/BE)
# - Non-colliding specific IPv4 (192.168.1.1) and pure IPv6 loopback (::1)
#   do NOT falsely block 127.0.0.1 bind
# - Own running psiphon service distinguished from foreign listener during
#   update/reinstall/already-running
# - Foreign processes are never killed and ports are never silently changed
# - Post-preflight bind race (SocksProxyPortInUse / HttpProxyPortInUse)

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

grep_i() {
    grep -E -i "$1" >/dev/null 2>&1
}

# Helper: write custom IPv4/IPv6 /proc/net/tcp* rows with explicit inode
seed_tcp4_row() {
    _st4_addr=$1
    _st4_port=$2
    _st4_inode=${3:-0}
    _st4_hex=$(printf '%04X' "$_st4_port")
    printf '  0: %s:%s 00000000:0000 0A 00000000:00000000 00:00000000 00000000 0 0 %s 1 00000000 100 0 0 10 0\n' \
        "$_st4_addr" "$_st4_hex" "$_st4_inode" >> "$ROOT/net_tcp"
}

seed_tcp6_row() {
    _st6_addr=$1
    _st6_port=$2
    _st6_inode=${3:-0}
    _st6_hex=$(printf '%04X' "$_st6_port")
    printf '  0: %s:%s 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000 0 0 %s 1 00000000 100 0 0 10 0\n' \
        "$_st6_addr" "$_st6_hex" "$_st6_inode" >> "$ROOT/net_tcp6"
}

run_init() {
    PSIPHON_MANUAL_START=1 "$P3_INIT" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

# ---------------------------------------------------------------------------
# 1. S99psiphon start rejects busy SOCKS5/HTTP ports (IPv4/IPv6/wildcard/BE)
# ---------------------------------------------------------------------------
printf '\n--- S99psiphon start preflight: IPv4 loopback LE & BE conflict ---\n'
p3_root_new
p3_make_release 0.2.1 working
p3_set_latest 0.2.1
p3_net_files_init
p3_run_install --version 0.2.1 --socks-port 10810 --http-port 18080 --no-watchdog
assert_rc "baseline install ok" 0 "$WD_RC"
run_init stop
assert_service_stopped "baseline stopped"

# IPv4 127.0.0.1 LE on SOCKS port
p3_net_files_init
seed_tcp4_row 0100007F 10810 99001
run_init start
assert_rc "start blocked when IPv4 LE loopback SOCKS port is busy" 1 "$WD_RC"
assert_service_stopped "service did not start on busy LE SOCKS port"
if combined_output | grep_i '10810|in use|busy|conflict'; then
    pass "error mentions busy SOCKS port 10810"
else
    fail "error mentions busy SOCKS port 10810"
fi
assert_file_contains "SOCKS_PORT was not silently modified" "$P3_SETTINGS" "SOCKS_PORT=10810"

# IPv4 127.0.0.1 BE (MIPS) on SOCKS port
p3_net_files_init
seed_tcp4_row 7F000001 10810 99002
run_init start
assert_rc "start blocked when IPv4 BE loopback SOCKS port is busy" 1 "$WD_RC"
assert_service_stopped "service did not start on busy BE SOCKS port"

# IPv4 wildcard 0.0.0.0 on HTTP port
p3_net_files_init
seed_tcp4_row 00000000 18080 99003
run_init start
assert_rc "start blocked when IPv4 wildcard holds enabled HTTP port" 1 "$WD_RC"
assert_service_stopped "service did not start on wildcard HTTP port"
assert_file_contains "HTTP_PORT was not silently modified" "$P3_SETTINGS" "HTTP_PORT=18080"

# IPv6 wildcard :: on SOCKS port
p3_net_files_init
seed_tcp6_row 00000000000000000000000000000000 10810 99004
run_init start
assert_rc "start blocked when IPv6 wildcard :: holds SOCKS port" 1 "$WD_RC"
assert_service_stopped "service did not start on IPv6 wildcard"

# IPv4-mapped IPv6 ::ffff:127.0.0.1 (LE and BE) on SOCKS port
p3_net_files_init
seed_tcp6_row 0000000000000000FFFF00000100007F 10810 99005
run_init start
assert_rc "start blocked on IPv4-mapped ::ffff:127.0.0.1 (LE)" 1 "$WD_RC"
assert_service_stopped "service stopped on ::ffff:127.0.0.1 LE"

p3_net_files_init
seed_tcp6_row 00000000000000000000FFFF7F000001 10810 99006
run_init start
assert_rc "start blocked on IPv4-mapped ::ffff:127.0.0.1 (BE)" 1 "$WD_RC"
assert_service_stopped "service stopped on ::ffff:127.0.0.1 BE"

# IPv4-mapped IPv6 wildcard ::ffff:0.0.0.0
p3_net_files_init
seed_tcp6_row 0000000000000000FFFF000000000000 10810 99007
run_init start
assert_rc "start blocked on IPv4-mapped wildcard ::ffff:0.0.0.0 (LE)" 1 "$WD_RC"
assert_service_stopped "service stopped on ::ffff:0.0.0.0 LE"

# ---------------------------------------------------------------------------
# 2. Non-colliding specific IPv4 (192.168.1.1) and IPv6 ::1 do NOT block 127.0.0.1
# ---------------------------------------------------------------------------
printf '\n--- non-colliding specific IPv4 (192.168.1.1) and IPv6 ::1 allow start & install ---\n'
p3_net_files_init
# 192.168.1.1 in LE hex = 0101A8C0
seed_tcp4_row 0101A8C0 10810 99010
# ::1 in LE hex = 00000000000000000000000001000000
seed_tcp6_row 00000000000000000000000001000000 18080 99011
run_init start
assert_rc "start succeeds when only non-colliding 192.168.1.1 and ::1 listen" 0 "$WD_RC"
assert_service_running "service running alongside non-colliding listeners"
run_init stop
assert_service_stopped "service stopped cleanly"

# Disabled HTTP port being busy does NOT block start
p3_net_files_init
p3_run_cli config set HTTP_ENABLED 0
assert_rc "disable HTTP ok" 0 "$WD_RC"
seed_tcp4_row 0100007F 18080 99012
run_init start
assert_rc "start succeeds when disabled HTTP port is busy" 0 "$WD_RC"
assert_service_running "service running with disabled busy HTTP port"
run_init stop

# ---------------------------------------------------------------------------
# 3. install.sh fresh install, reinstall, and --update own-vs-foreign distinction
# ---------------------------------------------------------------------------
printf '\n--- install.sh fresh install allows non-colliding 192.168.1.1, blocks 127.0.0.1/wildcard ---\n'
p3_root_new
p3_make_release 0.2.1 working
p3_make_release 0.2.2 working
p3_set_latest 0.2.2
p3_net_files_init
seed_tcp4_row 0101A8C0 10810 99020
p3_run_install --version 0.2.1 --socks-port 10810 --no-watchdog
assert_rc "fresh install succeeds with non-colliding 192.168.1.1:10810" 0 "$WD_RC"
assert_service_running "fresh install service running"

# Update while own running service holds 127.0.0.1:10810 must succeed
p3_net_files_init
seed_tcp4_row 0100007F 10810 0
# In mock env, our own service is running; simulate its listener disappearing after stop
# by testing update when own service is running with mock tcp cleared on stop,
# AND separately testing reinstall to a DIFFERENT busy port (foreign conflict).
p3_run_install --version 0.2.2 --socks-port 10820 --no-watchdog
assert_rc "reinstall to free port 10820 succeeds even while old port 10810 was ours" 0 "$WD_RC"
assert_service_running "reinstalled on 10820"

# Now a foreign process listens on 10830 (127.0.0.1); reinstall with --socks-port 10830 must fail BEFORE changing active install!
p3_net_files_init
seed_tcp4_row 0100007F 10830 99030
p3_run_install --version 0.2.2 --force --socks-port 10830 --no-watchdog
assert_rc "reinstall to busy foreign port 10830 fails" 1 "$WD_RC"
assert_file_contains "settings still keep previous SOCKS_PORT 10820" "$P3_SETTINGS" "SOCKS_PORT=10820"

# Foreign wildcard on current port 10820 must fail even during --update
p3_net_files_init
seed_tcp4_row 00000000 10820 99031
p3_run_install --update --version 0.2.2 --force
assert_rc "update blocked when wildcard holds SOCKS port" 1 "$WD_RC"

# Foreign listener while service is STOPPED must block --update before activation
p3_net_files_init
run_init stop
assert_service_stopped "stopped before update conflict test"
seed_tcp4_row 0100007F 10820 99032
p3_run_install --update --version 0.2.2 --force
assert_rc "update while stopped blocked when foreign process holds 127.0.0.1:10820" 1 "$WD_RC"

# ---------------------------------------------------------------------------
# 4. Post-preflight bind race (SocksProxyPortInUse / HttpProxyPortInUse)
# ---------------------------------------------------------------------------
printf '\n--- post-preflight bind race detected via SocksProxyPortInUse notice ---\n'
p3_root_new
p3_make_release 0.2.1 working
p3_set_latest 0.2.1
p3_net_files_init
p3_run_install --version 0.2.1 --socks-port 10810 --no-watchdog
assert_rc "race test baseline install ok" 0 "$WD_RC"
run_init stop
assert_service_stopped "race test stopped"

# Replace core binary in active dir with a stub that simulates losing a bind race
_race_core="$P3_LIB_DIR/0.2.1/sbin/psiphon-tunnel-core"
cp "$_race_core" "${_race_core}.orig"
cat > "$_race_core" <<'EOF'
#!/bin/sh
printf '{"data":{"port":10810},"noticeType":"SocksProxyPortInUse","timestamp":"2026-12-25T10:00:00.000Z"}\n' >&2
exit 1
EOF
chmod 755 "$_race_core"

p3_net_files_init
run_init start
assert_rc "start detects post-preflight bind race and exits 1" 1 "$WD_RC"
assert_service_stopped "service stopped after bind race (not looping)"
if combined_output | grep_i 'port.*in use|bind|10810'; then
    pass "bind race reports clear port-in-use error"
else
    fail "bind race reports clear port-in-use error"
fi

# After clearing the race and restoring working core, stale SocksProxyPortInUse
# in client.log must NOT cause the next clean start to fail.
mv "${_race_core}.orig" "$_race_core"
p3_net_files_init
run_init start
assert_rc "subsequent clean start ignores stale SocksProxyPortInUse in client.log" 0 "$WD_RC"
assert_service_running "service stays running after clean recovery start"
run_init stop
assert_service_stopped "clean recovery start stopped cleanly"

# ---------------------------------------------------------------------------
# 5. Foreign process is NEVER killed by preflight or start failure
# ---------------------------------------------------------------------------
printf '\n--- foreign process stays alive when start is refused ---\n'
sleep 30 &
_foreign_pid=$!
track_pid "$_foreign_pid"
p3_net_files_init
seed_tcp4_row 0100007F 10810 99099
run_init start
assert_rc "start refused on busy port" 1 "$WD_RC"
if kill -0 "$_foreign_pid" 2>/dev/null; then
    pass "foreign process was not killed"
else
    fail "foreign process was killed!"
fi
kill "$_foreign_pid" 2>/dev/null || true
wait "$_foreign_pid" 2>/dev/null || true

# ---------------------------------------------------------------------------
# 6. port_listener_state: unreadable IPv4 table with empty IPv6 table -> unknown
# ---------------------------------------------------------------------------
printf '\n--- port_listener_state when /proc/net/tcp is missing but /proc/net/tcp6 is readable ---\n'
p3_net_files_init
rm -f "$ROOT/net_tcp"
_st_out="$(PSIPHON_ROOT="$ROOT" PSIPHON_NET_TCP_FILE="$ROOT/net_tcp" PSIPHON_NET_TCP6_FILE="$ROOT/net_tcp6" \
    "$P3_CLI" status --kv 2>/dev/null || true)"
assert_contains "unreadable IPv4 + empty IPv6 reports listener.state=unknown" "$_st_out" "listener.state=unknown"

seed_tcp6_row 00000000000000000000000000000000 10810 99100
_st_out="$(PSIPHON_ROOT="$ROOT" PSIPHON_NET_TCP_FILE="$ROOT/net_tcp" PSIPHON_NET_TCP6_FILE="$ROOT/net_tcp6" \
    "$P3_CLI" status --kv 2>/dev/null || true)"
assert_contains "unreadable IPv4 + IPv6 wildcard still reports listener.state=wildcard" "$_st_out" "listener.state=wildcard"

# ---------------------------------------------------------------------------
# 7. Partial /proc/net/tcp unavailability & awk failure consistency
# ---------------------------------------------------------------------------
printf '\n--- partial /proc/net/tcp missing + empty /proc/net/tcp6 -> unknown everywhere ---\n'
p3_net_files_init
rm -f "$ROOT/net_tcp"
_doc_out="$(PSIPHON_ROOT="$ROOT" PSIPHON_NET_TCP_FILE="$ROOT/net_tcp" PSIPHON_NET_TCP6_FILE="$ROOT/net_tcp6" \
    "$P3_CLI" doctor 2>&1 || true)"
assert_contains "doctor reports unknown (not no) when /proc/net/tcp unreadable and tcp6 empty" \
    "$_doc_out" "listener state unknown"

# install.sh must warn (unknown) rather than silently treating port as free
p3_root_new
p3_make_release 0.2.1 working
p3_set_latest 0.2.1
p3_net_files_init
rm -f "$ROOT/net_tcp"
p3_run_install --version 0.2.1 --socks-port 10810 --no-watchdog
assert_rc "install continues with warning when /proc/net/tcp unreadable" 0 "$WD_RC"
assert_contains "install warns cannot check listening ports when IPv4 table missing" \
    "$(combined_output)" "cannot check listening ports"
run_init stop
assert_service_stopped "stopped after partial-proc install"

printf '\n--- awk read error must return unknown (never silent free/no) ---\n'
p3_net_files_init
_bad_awk_dir="$ROOT/badawk"
mkdir -p "$_bad_awk_dir"
cat > "$_bad_awk_dir/awk" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod 755 "$_bad_awk_dir/awk"
_st_awk_out="$(PATH="$_bad_awk_dir:$PATH" PSIPHON_ROOT="$ROOT" \
    PSIPHON_NET_TCP_FILE="$ROOT/net_tcp" PSIPHON_NET_TCP6_FILE="$ROOT/net_tcp6" \
    "$P3_CLI" status --kv 2>/dev/null || true)"
assert_contains "awk failure yields listener.state=unknown (not no)" \
    "$_st_awk_out" "listener.state=unknown"
_doc_awk_out="$(PATH="$_bad_awk_dir:$PATH" PSIPHON_ROOT="$ROOT" \
    PSIPHON_NET_TCP_FILE="$ROOT/net_tcp" PSIPHON_NET_TCP6_FILE="$ROOT/net_tcp6" \
    "$P3_CLI" doctor 2>&1 || true)"
assert_contains "doctor reports unknown when awk fails" \
    "$_doc_awk_out" "listener state unknown"

# ---------------------------------------------------------------------------
# 8. Slow-start (MIPS-like) delayed bind race (core fails after 1s)
# ---------------------------------------------------------------------------
printf '\n--- delayed bind race (slow MIPS startup: core emits SocksProxyPortInUse after 1s) ---\n'
_slow_core="$P3_LIB_DIR/0.2.1/sbin/psiphon-tunnel-core"
cp "$_slow_core" "${_slow_core}.orig2"
cat > "$_slow_core" <<'EOF'
#!/bin/sh
sleep 1
printf '{"data":{"port":10810},"noticeType":"SocksProxyPortInUse","timestamp":"2026-12-25T10:05:00.000Z"}\n' >&2
exit 1
EOF
chmod 755 "$_slow_core"
p3_net_files_init
run_init start
assert_rc "start detects delayed (1s) bind race and exits 1" 1 "$WD_RC"
assert_service_stopped "service stopped after delayed bind race"
mv "${_slow_core}.orig2" "$_slow_core"

finish_tests
