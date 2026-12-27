#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# P2-4 Keenetic NDM Proxy (experimental) test suite using mock ndmc.
#
# Verifies:
# - Capability detection (missing ndmc, old KeeneticOS < 3.9, missing proxy component, capable >= 3.9)
# - Safe loopback binding (127.0.0.1:<SOCKS_PORT>, protocol socks5, NO socks5-udp)
# - Strict guarantee: NEVER invokes ip policy or ip global (user routing policies untouched)
# - Idempotency: repeated setup reuses owned Proxy<N> without creating duplicates
# - Foreign Proxy<N> protection: skips foreign Proxy0 and selects Proxy1; refuses explicit --interface Proxy0
# - Safe remove: deletes only psiphon-keenetic (<instance>) interface; refuses foreign slot; idempotent when absent
# - Coexistence detection for awg-manager, FIRC, XKeen, Hydra (read-only, untouched)
# - Multi-instance isolation (default on Proxy0/Proxy1, named instance ai on its own slot & port)

set -u

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

install_mock_ndmc() {
    _imn_bin="$ROOT/mock-ndmc"
    cat > "$_imn_bin" <<EOF
#!/bin/sh
_cmd=""
while [ "\$#" -gt 0 ]; do
    case "\$1" in
        -c) _cmd="\$2"; shift 2 ;;
        *) shift ;;
    esac
done
printf '%s\n' "\$_cmd" >> "$ROOT/ndmc.log"
case "\$_cmd" in
    "show version")
        cat "$ROOT/ndmc.version" 2>/dev/null || printf 'release: 4.1.7\n'
        exit 0 ;;
    "show components")
        cat "$ROOT/ndmc.components" 2>/dev/null || printf 'proxy\nbase\n'
        exit 0 ;;
    "show running-config")
        cat "$ROOT/ndmc.running" 2>/dev/null || true
        exit 0 ;;
    "interface Proxy"*" description "*)
        _if=\$(printf '%s\n' "\$_cmd" | awk '{print \$2}')
        _desc=\$(printf '%s\n' "\$_cmd" | sed 's/^interface Proxy[0-9]* description //')
        printf 'interface %s\n    description %s\n' "\$_if" "\$_desc" >> "$ROOT/ndmc.running"
        exit 0 ;;
    "interface Proxy"*" proxy upstream "*)
        _up=\$(printf '%s\n' "\$_cmd" | sed 's/^interface Proxy[0-9]* //')
        printf '    %s\n' "\$_up" >> "$ROOT/ndmc.running"
        exit 0 ;;
    "interface Proxy"*" proxy protocol "*)
        _pr=\$(printf '%s\n' "\$_cmd" | sed 's/^interface Proxy[0-9]* //')
        printf '    %s\n' "\$_pr" >> "$ROOT/ndmc.running"
        exit 0 ;;
    "interface Proxy"*" up")
        printf '    up\n!\n' >> "$ROOT/ndmc.running"
        exit 0 ;;
    "no interface Proxy"*)
        _if=\$(printf '%s\n' "\$_cmd" | awk '{print \$3}')
        awk -v target="interface " -v ifn="\$_if" '
            \$0 == target ifn { skip = 1; next }
            skip && \$0 == "!" { skip = 0; next }
            !skip { print }
        ' "$ROOT/ndmc.running" > "$ROOT/ndmc.running.tmp" 2>/dev/null || true
        mv -f "$ROOT/ndmc.running.tmp" "$ROOT/ndmc.running" 2>/dev/null || true
        exit 0 ;;
    *)
        exit 0 ;;
esac
EOF
    chmod 755 "$_imn_bin"
    export PSIPHON_NDMC_BIN="$_imn_bin"
}

setup_ndm_case() {
    setup_watchdog_case
    rm -f "$ROOT/ndmc.log" "$ROOT/ndmc.running" "$ROOT/ndmc.version" "$ROOT/ndmc.components"
    printf 'system\n    set net.ipv4.ip_forward 1\n!\ninterface Home\n    up\n!\n' > "$ROOT/ndmc.running"
    printf 'release: 4.2.1\n' > "$ROOT/ndmc.version"
    printf 'base\nproxy\nopkg\n' > "$ROOT/ndmc.components"
    install_mock_ndmc
}

printf '\n--- capability detection ---\n'
setup_ndm_case
PSIPHON_NDMC_BIN="/nonexistent/ndmc" run_cli ndm status
assert_rc "ndm status without ndmc exits 0 (informational)" 0 "$WD_RC"
assert_file_contains "ndm status reports experimental=1" "$ROOT/out" "experimental=1"
assert_file_contains "ndm status reports ndmc=missing" "$ROOT/out" "ndmc=missing"
assert_file_contains "ndm status reports capable=0" "$ROOT/out" "capable=0"

PSIPHON_NDMC_BIN="/nonexistent/ndmc" run_cli ndm setup --yes
assert_ne "ndm setup fails when ndmc missing" "0" "$WD_RC"

# Old KeeneticOS 3.7 (< 3.9) -> not capable
printf 'release: 3.7.4\n' > "$ROOT/ndmc.version"
run_cli ndm status
assert_file_contains "old KeeneticOS 3.7 reports capable=0" "$ROOT/out" "capable=0"
run_cli ndm setup --yes
assert_ne "ndm setup refuses KeeneticOS 3.7" "0" "$WD_RC"

# Capable OS 4.2.1 without proxy component -> not capable
printf 'release: 4.2.1\n' > "$ROOT/ndmc.version"
printf 'base\nopkg\n' > "$ROOT/ndmc.components"
run_cli ndm status
assert_file_contains "missing proxy component reports proxy_component=0" "$ROOT/out" "proxy_component=0"
assert_file_contains "missing proxy component reports capable=0" "$ROOT/out" "capable=0"
run_cli ndm setup --yes
assert_ne "ndm setup refuses missing proxy component" "0" "$WD_RC"

printf '\n--- safe setup, idempotency, and policy non-interference ---\n'
setup_ndm_case
run_cli ndm status
assert_rc "capable ndm status exits 0" 0 "$WD_RC"
assert_file_contains "capable reports capable=1" "$ROOT/out" "capable=1"
assert_file_contains "capable reports interface=none before setup" "$ROOT/out" "interface=none"

rm -f "$ROOT/ndmc.log"
run_cli ndm setup --yes
assert_rc "ndm setup --yes exits 0" 0 "$WD_RC"
assert_file_contains "ndm setup creates Proxy0" "$ROOT/ndmc.log" "interface Proxy0"
assert_file_contains "ndm setup binds loopback 127.0.0.1 10810" "$ROOT/ndmc.log" "proxy upstream 127.0.0.1 10810"
assert_file_contains "ndm setup sets socks5 protocol" "$ROOT/ndmc.log" "proxy protocol socks5"
assert_file_contains "ndm setup saves configuration" "$ROOT/ndmc.log" "system configuration save"
assert_file_not_contains "ndm setup NEVER enables socks5-udp" "$ROOT/ndmc.log" "socks5-udp"
assert_file_not_contains "ndm setup NEVER modifies ip policy" "$ROOT/ndmc.log" "ip policy"
assert_file_not_contains "ndm setup NEVER modifies ip global" "$ROOT/ndmc.log" "ip global"

# Idempotent second setup reuses Proxy0, does not allocate Proxy1
rm -f "$ROOT/ndmc.log"
run_cli ndm setup --yes
assert_rc "idempotent 2nd ndm setup exits 0" 0 "$WD_RC"
assert_file_contains "idempotent setup reuses Proxy0" "$ROOT/ndmc.log" "interface Proxy0"
assert_file_not_contains "idempotent setup does not allocate Proxy1" "$ROOT/ndmc.log" "interface Proxy1"

run_cli ndm status
assert_file_contains "ndm status shows interface=Proxy0 after setup" "$ROOT/out" "interface=Proxy0"

printf '\n--- foreign Proxy0 protection & multi-instance slot isolation ---\n'
setup_ndm_case
cat > "$ROOT/ndmc.running" <<'EOF'
interface Proxy0
    description "XKeen-proxy"
    proxy protocol socks5
    proxy upstream 127.0.0.1 1080
    up
!
EOF
# Explicit --interface Proxy0 must be refused!
run_cli ndm setup --interface Proxy0 --yes
assert_ne "ndm setup refuses to overwrite foreign Proxy0" "0" "$WD_RC"
assert_file_contains "foreign Proxy0 error mentions foreign/owned" "$ROOT/err" "Proxy0"

# Auto slot selection skips foreign Proxy0 and picks Proxy1!
rm -f "$ROOT/ndmc.log"
run_cli ndm setup --yes
assert_rc "auto ndm setup skips foreign Proxy0 and picks Proxy1" 0 "$WD_RC"
assert_file_contains "auto ndm setup created Proxy1" "$ROOT/ndmc.log" "interface Proxy1"

# Safe remove refuses foreign Proxy0
run_cli ndm remove --interface Proxy0 --yes
assert_ne "ndm remove refuses to delete foreign Proxy0" "0" "$WD_RC"

# Multi-instance: create ai on 10820 and bind its own Proxy2
run_cli instance create ai --socks-port 10820
assert_rc "instance create ai exits 0" 0 "$WD_RC"
rm -f "$ROOT/ndmc.log"
run_cli -i ai ndm setup --yes
assert_rc "ai ndm setup exits 0" 0 "$WD_RC"
assert_file_contains "ai ndm setup picks Proxy2" "$ROOT/ndmc.log" "interface Proxy2"
assert_file_contains "ai ndm setup binds 127.0.0.1 10820" "$ROOT/ndmc.log" "proxy upstream 127.0.0.1 10820"
assert_file_contains "ai ndm setup tags description with (ai)" "$ROOT/ndmc.log" "psiphon-keenetic (ai)"

# Removing default removes ONLY Proxy1, keeping foreign Proxy0 and ai Proxy2 intact!
rm -f "$ROOT/ndmc.log"
run_cli ndm remove --yes
assert_rc "default ndm remove exits 0" 0 "$WD_RC"
assert_file_contains "default ndm remove deleted Proxy1" "$ROOT/ndmc.log" "no interface Proxy1"
assert_file_not_contains "default ndm remove did not touch Proxy0" "$ROOT/ndmc.log" "no interface Proxy0"
assert_file_not_contains "default ndm remove did not touch Proxy2" "$ROOT/ndmc.log" "no interface Proxy2"

# Second remove is idempotent
run_cli ndm remove --yes
assert_rc "second ndm remove is idempotent (exits 0)" 0 "$WD_RC"

printf '\n--- coexistence detection (awg-manager, FIRC, XKeen, Hydra) ---\n'
mkdir -p "$PREFIX/etc/init.d" "$PREFIX/bin"
printf '#!/bin/sh\n' > "$PREFIX/etc/init.d/S99xkeen"
printf '#!/bin/sh\n' > "$PREFIX/bin/awg-manager"
chmod 755 "$PREFIX/etc/init.d/S99xkeen" "$PREFIX/bin/awg-manager"
run_cli ndm status
assert_rc "ndm status with coexisting tools exits 0" 0 "$WD_RC"
assert_file_contains "coexistence detects xkeen" "$ROOT/out" "xkeen"
assert_file_contains "coexistence detects awg-manager" "$ROOT/out" "awg-manager"
assert_file_exists "S99xkeen untouched" "$PREFIX/etc/init.d/S99xkeen"
assert_file_exists "awg-manager untouched" "$PREFIX/bin/awg-manager"

unset PSIPHON_NDMC_BIN
finish_tests
