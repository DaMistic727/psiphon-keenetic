#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Regression suite for Audit Stage 02: A-03, A-04, A-22, A-53.
#
# Verifies:
# - A-03: show running-config error or empty output fails closed (capable=0,
#   scan=unknown; setup & remove refuse before sending any write command).
# - A-04: Exact description match (no substring false positive), proper section
#   termination on non-Proxy `interface ...` without `!`, CRLF handling, and
#   refusal on ambiguous multi-slot ownership.
# - A-22: Nonexistent instance or missing/duplicate SOCKS_PORT is rejected by
#   ndm setup before touching NDM (never silently defaults to port 10810).
# - A-53: Hung ndmc call is bounded by PSIPHON_NDMC_TIMEOUT and fails closed
#   without hanging CLI.

set -u

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_ndm_direct() {
    PSIPHON_ROOT="$ROOT" PSIPHON_NDMC_BIN="$MOCK_NDMC" \
        "$TEST_SHELL_BIN" "$REPO_DIR/sbin/psiphon-ndm" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

install_flex_ndmc() {
    MOCK_NDMC="$ROOT/mock-ndmc"
    cat > "$MOCK_NDMC" <<EOF
#!/bin/sh
_cmd=""
while [ "\$#" -gt 0 ]; do
    case "\$1" in
        -c) _cmd="\$2"; shift 2 ;;
        *) shift ;;
    esac
done
printf '%s\n' "\$_cmd" >> "$ROOT/ndmc.log"
if [ -f "$ROOT/ndmc.sleep" ]; then
    sleep "\$(cat "$ROOT/ndmc.sleep")"
fi
case "\$_cmd" in
    "show version")
        cat "$ROOT/ndmc.version" 2>/dev/null || printf 'release: 4.2.1\n'
        exit 0 ;;
    "show components")
        cat "$ROOT/ndmc.components" 2>/dev/null || printf 'base\nproxy\nopkg\n'
        exit 0 ;;
    "show running-config")
        if [ -f "$ROOT/ndmc.rc_fail" ]; then
            exit "\$(cat "$ROOT/ndmc.rc_fail")"
        fi
        cat "$ROOT/ndmc.running" 2>/dev/null || true
        exit 0 ;;
    *)
        exit 0 ;;
esac
EOF
    chmod 755 "$MOCK_NDMC"
}

setup_case() {
    setup_watchdog_case
    rm -f "$ROOT/ndmc.log" "$ROOT/ndmc.running" "$ROOT/ndmc.version" \
          "$ROOT/ndmc.components" "$ROOT/ndmc.rc_fail" "$ROOT/ndmc.sleep"
    printf 'release: 4.2.1\n' > "$ROOT/ndmc.version"
    printf 'base\nproxy\nopkg\n' > "$ROOT/ndmc.components"
    printf 'system\n    set net.ipv4.ip_forward 1\n!\ninterface Home\n    up\n!\n' > "$ROOT/ndmc.running"
    install_flex_ndmc
}

assert_no_ndm_writes() {
    _anw_desc=$1
    if [ ! -f "$ROOT/ndmc.log" ]; then
        pass "$_anw_desc (no ndmc calls)"
        return 0
    fi
    if grep -Eq '^(interface |no interface |system configuration save)' "$ROOT/ndmc.log"; then
        fail "$_anw_desc (unexpected write command in ndmc.log: $(cat "$ROOT/ndmc.log"))"
    else
        pass "$_anw_desc"
    fi
}

# ---------------------------------------------------------------------------
# A-03: show running-config error or empty output fails closed
# ---------------------------------------------------------------------------
printf '\n--- A-03: running-config read failure and empty output fail closed ---\n'
setup_case
printf '3\n' > "$ROOT/ndmc.rc_fail"

run_ndm_direct status
assert_rc "A-03: status with failing running-config exits 0" 0 "$WD_RC"
assert_file_contains "A-03: status reports capable=0 on scan error" "$ROOT/out" "capable=0"
assert_file_contains "A-03: status reports scan=unknown on scan error" "$ROOT/out" "scan=unknown"

rm -f "$ROOT/ndmc.log"
run_ndm_direct setup --yes
assert_ne "A-03: setup refuses on running-config error" "0" "$WD_RC"
assert_no_ndm_writes "A-03: setup sends zero writes on running-config error"

rm -f "$ROOT/ndmc.log"
run_ndm_direct remove --yes
assert_ne "A-03: remove refuses on running-config error" "0" "$WD_RC"
assert_no_ndm_writes "A-03: remove sends zero writes on running-config error"

# Empty running-config output must also fail closed
rm -f "$ROOT/ndmc.rc_fail" "$ROOT/ndmc.log"
: > "$ROOT/ndmc.running"
run_ndm_direct status
assert_file_contains "A-03: empty running-config reports capable=0" "$ROOT/out" "capable=0"
run_ndm_direct setup --yes
assert_ne "A-03: setup refuses on empty running-config" "0" "$WD_RC"
assert_no_ndm_writes "A-03: setup sends zero writes on empty running-config"

# ---------------------------------------------------------------------------
# A-04: Exact description match, non-Proxy section boundary, CRLF, ambiguity
# ---------------------------------------------------------------------------
printf '\n--- A-04: exact ownership match, section boundaries, CRLF, ambiguity ---\n'
setup_case
cat > "$ROOT/ndmc.running" <<'EOF'
system
    set net.ipv4.ip_forward 1
!
interface Proxy4
    description "old psiphon-keenetic (default) copy"
    proxy protocol socks5
    proxy upstream 127.0.0.1 1080
    up
!
EOF

run_ndm_direct status
assert_file_contains "A-04: partial-match Proxy4 is NOT owned" "$ROOT/out" "interface=none"
assert_file_contains "A-04: partial-match Proxy4 is listed as foreign" "$ROOT/out" "foreign_interfaces=Proxy4"

rm -f "$ROOT/ndmc.log"
run_ndm_direct remove --yes
assert_rc "A-04: remove with only partial-match foreign Proxy4 exits 0 (not-configured)" 0 "$WD_RC"
assert_file_contains "A-04: remove reports removed=0" "$ROOT/out" "removed=0"
assert_no_ndm_writes "A-04: remove never deletes partial-match Proxy4"

# Non-Proxy section immediately after Proxy0 WITHOUT '!' delimiter must close Proxy0!
setup_case
cat > "$ROOT/ndmc.running" <<'EOF'
interface Proxy0
    proxy protocol socks5
    proxy upstream 127.0.0.1 9999
interface Home
    description "psiphon-keenetic (default)"
    up
!
EOF
run_ndm_direct status
assert_file_contains "A-04: Home description after Proxy0 without ! does NOT own Proxy0" "$ROOT/out" "interface=none"
assert_file_contains "A-04: Proxy0 without description is foreign" "$ROOT/out" "foreign_interfaces=Proxy0"

# CRLF with exact match must be recognized cleanly
setup_case
printf 'interface Proxy2\r\n    description "psiphon-keenetic (default)"\r\n    proxy protocol socks5\r\n    proxy upstream 127.0.0.1 10810\r\n    up\r\n!\r\n' > "$ROOT/ndmc.running"
run_ndm_direct status
assert_file_contains "A-04: exact CRLF description recognized as Proxy2" "$ROOT/out" "interface=Proxy2"

# Ambiguous ownership (two slots with exact OWN_DESC) -> refuse auto setup/remove
setup_case
cat > "$ROOT/ndmc.running" <<'EOF'
interface Proxy0
    description "psiphon-keenetic (default)"
    up
!
interface Proxy3
    description "psiphon-keenetic (default)"
    up
!
EOF
rm -f "$ROOT/ndmc.log"
run_ndm_direct setup --yes
assert_ne "A-04: ambiguous multi-slot ownership refuses auto setup" "0" "$WD_RC"
assert_no_ndm_writes "A-04: ambiguous setup sends zero writes"

rm -f "$ROOT/ndmc.log"
run_ndm_direct remove --yes
assert_ne "A-04: ambiguous multi-slot ownership refuses auto remove" "0" "$WD_RC"
assert_no_ndm_writes "A-04: ambiguous remove sends zero writes"

# ---------------------------------------------------------------------------
# A-22: Nonexistent instance or missing/duplicate SOCKS_PORT rejected
# ---------------------------------------------------------------------------
printf '\n--- A-22: nonexistent instance and ambiguous SOCKS_PORT rejected ---\n'
setup_case
rm -f "$ROOT/ndmc.log"
PSIPHON_INSTANCE=ghost run_ndm_direct setup --yes
assert_ne "A-22: nonexistent instance ghost refused by setup" "0" "$WD_RC"
assert_no_ndm_writes "A-22: ghost setup sends zero writes"

# Named instance with settings.conf missing SOCKS_PORT
mkdir -p "$PREFIX/etc/psiphon/instances/noport"
printf 'WATCHDOG_PROFILE=lite\n' > "$PREFIX/etc/psiphon/instances/noport/settings.conf"
rm -f "$ROOT/ndmc.log"
PSIPHON_INSTANCE=noport run_ndm_direct setup --yes
assert_ne "A-22: named instance missing SOCKS_PORT refused" "0" "$WD_RC"
assert_no_ndm_writes "A-22: missing SOCKS_PORT sends zero writes"

# Named instance with duplicate SOCKS_PORT
mkdir -p "$PREFIX/etc/psiphon/instances/dupport"
printf 'SOCKS_PORT=10820\nSOCKS_PORT=10821\n' > "$PREFIX/etc/psiphon/instances/dupport/settings.conf"
rm -f "$ROOT/ndmc.log"
PSIPHON_INSTANCE=dupport run_ndm_direct setup --yes
assert_ne "A-22: duplicate SOCKS_PORT refused" "0" "$WD_RC"
assert_no_ndm_writes "A-22: duplicate SOCKS_PORT sends zero writes"

# ---------------------------------------------------------------------------
# A-53: Hung ndmc call is bounded by timeout
# ---------------------------------------------------------------------------
printf '\n--- A-53: hung ndmc bounded by PSIPHON_NDMC_TIMEOUT ---\n'
setup_case
printf '30\n' > "$ROOT/ndmc.sleep"
_t0=$(date +%s)
PSIPHON_NDMC_TIMEOUT=1 run_ndm_direct setup --yes
_t1=$(date +%s)
_dt=$((_t1 - _t0))
assert_ne "A-53: hung ndmc setup fails" "0" "$WD_RC"
assert_no_ndm_writes "A-53: hung ndmc setup sends zero writes"
if [ "$_dt" -le 10 ]; then
    pass "A-53: hung ndmc terminated within bounded time (${_dt}s <= 10s)"
else
    fail "A-53: hung ndmc took too long (${_dt}s)"
fi

# ---------------------------------------------------------------------------
# A-62: Bare psiphon-ndm defaults cleanly to status (no shift error)
# ---------------------------------------------------------------------------
printf '\n--- A-62: bare psiphon-ndm matches psiphon-ndm status ---\n'
setup_case
run_ndm_direct
_a62_bare_rc=$WD_RC
_a62_bare_out=$(cat "$ROOT/out")
_a62_bare_err=$(cat "$ROOT/err")
run_ndm_direct status
_a62_st_rc=$WD_RC
_a62_st_out=$(cat "$ROOT/out")
assert_eq "A-62: bare psiphon-ndm exits same as status" "$_a62_st_rc" "$_a62_bare_rc"
assert_eq "A-62: bare psiphon-ndm stdout matches status" "$_a62_st_out" "$_a62_bare_out"
assert_eq "A-62: bare psiphon-ndm emits empty stderr (no shift error)" "" "$_a62_bare_err"
run_ndm_direct bogus-subcmd
assert_rc "A-62: unknown subcommand still exits 2" 2 "$WD_RC"

finish_tests
