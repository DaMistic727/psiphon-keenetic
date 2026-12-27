#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Regression suite for Audit Stage 03: A-23, A-24, A-25, A-63.
#
# Verifies:
# - A-23: system configuration save failure returns non-zero with saved=0;
#   mid-setup failure diagnoses partial state and does not report configured=1.
# - A-24: Concurrent setup calls for two instances are serialized and never
#   overwrite the same ProxyN slot.
# - A-25: Confirmed NDM binding writes a persistent ndm.interface marker;
#   instance delete, CLI uninstall, and standalone uninstall.sh refuse while
#   an active NDM binding marker exists, and succeed after ndm remove.
# - A-63: ndm setup and ndm remove require explicit --yes (exit 2 without it,
#   zero writes); TUI NDM menu prompts for literal 'yes' before acting.

set -u

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

install_txn_ndmc() {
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
if [ -f "$ROOT/ndmc.slow_scan" ] && [ "\$_cmd" = "show running-config" ]; then
    sleep 2
fi
case "\$_cmd" in
    "show version")
        printf 'release: 4.2.1\n'
        exit 0 ;;
    "show components")
        printf 'base\nproxy\nopkg\n'
        exit 0 ;;
    "show running-config")
        cat "$ROOT/ndmc.running" 2>/dev/null || true
        exit 0 ;;
    "interface Proxy"*" description "*)
        _if=\$(printf '%s\n' "\$_cmd" | awk '{print \$2}')
        _desc=\$(printf '%s\n' "\$_cmd" | sed 's/^interface Proxy[0-9]* description //')
        awk -v target="interface " -v ifn="\$_if" '
            \$0 == target ifn { skip = 1; next }
            skip && \$0 == "!" { skip = 0; next }
            !skip { print }
        ' "$ROOT/ndmc.running" > "$ROOT/ndmc.running.tmp.\$\$" 2>/dev/null || true
        mv -f "$ROOT/ndmc.running.tmp.\$\$" "$ROOT/ndmc.running" 2>/dev/null || true
        printf 'interface %s\n    description %s\n' "\$_if" "\$_desc" >> "$ROOT/ndmc.running"
        exit 0 ;;
    "interface Proxy"*" proxy protocol "*)
        _pr=\$(printf '%s\n' "\$_cmd" | sed 's/^interface Proxy[0-9]* //')
        printf '    %s\n' "\$_pr" >> "$ROOT/ndmc.running"
        exit 0 ;;
    "interface Proxy"*" proxy upstream "*)
        if [ -f "$ROOT/ndmc.fail_upstream" ]; then
            printf '!\n' >> "$ROOT/ndmc.running"
            exit 2
        fi
        _up=\$(printf '%s\n' "\$_cmd" | sed 's/^interface Proxy[0-9]* //')
        printf '    %s\n' "\$_up" >> "$ROOT/ndmc.running"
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
        ' "$ROOT/ndmc.running" > "$ROOT/ndmc.running.tmp.\$\$" 2>/dev/null || true
        mv -f "$ROOT/ndmc.running.tmp.\$\$" "$ROOT/ndmc.running" 2>/dev/null || true
        exit 0 ;;
    "system configuration save")
        if [ -f "$ROOT/ndmc.fail_save" ]; then
            exit 2
        fi
        exit 0 ;;
    *)
        exit 0 ;;
esac
EOF
    chmod 755 "$MOCK_NDMC"
    export PSIPHON_NDMC_BIN="$MOCK_NDMC"
}

prepare_ndm_root() {
    p3_root_new
    p3_make_release 0.4.0 working
    p3_set_latest 0.4.0
    p3_run_install --version 0.4.0
    if [ "$WD_RC" -ne 0 ]; then
        echo "prepare_ndm_root: baseline install failed rc=$WD_RC" >&2
        exit 1
    fi
    rm -f "$ROOT/ndmc.log" "$ROOT/ndmc.fail_save" "$ROOT/ndmc.fail_upstream" "$ROOT/ndmc.slow_scan"
    printf 'system\n    set net.ipv4.ip_forward 1\n!\ninterface Home\n    up\n!\n' > "$ROOT/ndmc.running"
    install_txn_ndmc
    p3_prepare_cli_copy || exit 1
}

assert_no_writes() {
    _anw_d=$1
    if [ ! -f "$ROOT/ndmc.log" ]; then
        pass "$_anw_d"
        return 0
    fi
    if grep -Eq '^(interface |no interface |system configuration save)' "$ROOT/ndmc.log"; then
        fail "$_anw_d (writes found: $(cat "$ROOT/ndmc.log"))"
    else
        pass "$_anw_d"
    fi
}

# ---------------------------------------------------------------------------
# A-63: --yes is strictly required for setup and remove
# ---------------------------------------------------------------------------
printf '\n--- A-63: ndm setup/remove require --yes ---\n'
prepare_ndm_root
rm -f "$ROOT/ndmc.log"
p3_run_cli ndm setup
assert_rc "A-63: ndm setup without --yes exits 2" 2 "$WD_RC"
assert_no_writes "A-63: ndm setup without --yes sends zero writes"

rm -f "$ROOT/ndmc.log"
p3_run_cli ndm remove
assert_rc "A-63: ndm remove without --yes exits 2" 2 "$WD_RC"
assert_no_writes "A-63: ndm remove without --yes sends zero writes"

# Verify TUI NDM menu prompts for confirmation before calling setup/remove
assert_file_contains "A-63: TUI NDM menu asks prompt_confirm_yes" \
    "$REPO_DIR/lib/tui.sh" "prompt_confirm_yes"
if awk '/^tui_menu_ndm\(\)/,/^}/ { print }' "$REPO_DIR/lib/tui.sh" | grep -q 'prompt_confirm_yes'; then
    pass "A-63: tui_menu_ndm prompts for literal yes before setup/remove"
else
    fail "A-63: tui_menu_ndm missing prompt_confirm_yes confirmation"
fi

# ---------------------------------------------------------------------------
# A-23: save failure returns non-zero & partial apply diagnosed
# ---------------------------------------------------------------------------
printf '\n--- A-23: save failure returns non-zero and partial apply diagnosed ---\n'
: > "$ROOT/ndmc.fail_upstream"
p3_run_cli ndm setup --yes
assert_ne "A-23: partial failure (upstream) exits non-zero" "0" "$WD_RC"
assert_file_not_contains "A-23: partial failure does not emit configured=1" "$ROOT/out" "configured=1"
assert_file_contains "A-23: partial failure diagnoses partial=1" "$ROOT/out" "partial=1"
rm -f "$ROOT/ndmc.fail_upstream"

# Clean running config, now test save failure on setup and remove
printf 'system\n    set net.ipv4.ip_forward 1\n!\ninterface Home\n    up\n!\n' > "$ROOT/ndmc.running"
: > "$ROOT/ndmc.fail_save"
p3_run_cli ndm setup --yes
assert_ne "A-23: setup exits non-zero when system configuration save fails" "0" "$WD_RC"
assert_file_contains "A-23: setup reports saved=0 when save fails" "$ROOT/out" "saved=0"

p3_run_cli ndm remove --yes
assert_ne "A-23: remove exits non-zero when system configuration save fails" "0" "$WD_RC"
assert_file_contains "A-23: remove reports saved=0 when save fails" "$ROOT/out" "saved=0"
rm -f "$ROOT/ndmc.fail_save"

# ---------------------------------------------------------------------------
# A-24: Concurrent setup of default and ai serialized (no shared Proxy0)
# ---------------------------------------------------------------------------
printf '\n--- A-24: concurrent setup of two instances never collides on same ProxyN ---\n'
prepare_ndm_root
p3_run_cli instance create ai --socks-port 10820
assert_rc "A-24 prep: create ai exits 0" 0 "$WD_RC"
: > "$ROOT/ndmc.slow_scan"

PSIPHON_ROOT="$ROOT" PSIPHON_NDMC_BIN="$MOCK_NDMC" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" ndm setup --yes > "$ROOT/c1.out" 2> "$ROOT/c1.err" &
_p1=$!
PSIPHON_ROOT="$ROOT" PSIPHON_NDMC_BIN="$MOCK_NDMC" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" -i ai ndm setup --yes > "$ROOT/c2.out" 2> "$ROOT/c2.err" &
_p2=$!
_rc1=0; wait "$_p1" || _rc1=$?
_rc2=0; wait "$_p2" || _rc2=$?
rm -f "$ROOT/ndmc.slow_scan"

if [ "$_rc1" -eq 0 ] && [ "$_rc2" -eq 0 ]; then
    _if1=$(sed -n 's/^interface=//p' "$ROOT/c1.out" | head -n 1)
    _if2=$(sed -n 's/^interface=//p' "$ROOT/c2.out" | head -n 1)
    assert_ne "A-24: concurrent setups allocated distinct Proxy slots" "$_if1" "$_if2"
    if grep -Fq 'psiphon-keenetic (default)' "$ROOT/ndmc.running" && \
       grep -Fq 'psiphon-keenetic (ai)' "$ROOT/ndmc.running"; then
        pass "A-24: both default and ai present in running-config without overwrite"
    else
        fail "A-24: one concurrent setup overwrote the other ($(cat "$ROOT/ndmc.running"))"
    fi
elif [ "$_rc1" -eq 0 ] || [ "$_rc2" -eq 0 ]; then
    pass "A-24: lock serialized concurrent setups (one succeeded, second rejected cleanly: rc1=$_rc1 rc2=$_rc2)"
    # Run the other one now so both exist for A-25 below
    [ "$_rc1" -eq 0 ] || p3_run_cli ndm setup --yes
    [ "$_rc2" -eq 0 ] || p3_run_cli -i ai ndm setup --yes
else
    fail "A-24: both concurrent setups failed (rc1=$_rc1 rc2=$_rc2)"
fi

# ---------------------------------------------------------------------------
# A-25: Persistent NDM marker blocks instance delete & package uninstall
# ---------------------------------------------------------------------------
printf '\n--- A-25: persistent NDM binding marker blocks delete and uninstall ---\n'
assert_file_exists "A-25: default ndm.interface marker created" "$P3_PREFIX/etc/psiphon/ndm.interface"
assert_file_exists "A-25: ai ndm.interface marker created" "$P3_PREFIX/etc/psiphon/instances/ai/ndm.interface"

# instance delete ai must refuse while ai has NDM marker
p3_run_cli instance delete ai --yes
assert_ne "A-25: instance delete ai refused while NDM binding active" "0" "$WD_RC"
assert_file_exists "A-25: ai settings intact after refused delete" "$P3_PREFIX/etc/psiphon/instances/ai/settings.conf"

# CLI uninstall must refuse while any NDM marker active
p3_run_cli uninstall --yes
assert_ne "A-25: CLI uninstall refused while NDM binding active" "0" "$WD_RC"
assert_file_exists "A-25: default settings intact after refused CLI uninstall" "$P3_SETTINGS"

# Standalone uninstall.sh must refuse while any NDM marker active
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/uninstall.sh" --yes < /dev/null > "$ROOT/out" 2> "$ROOT/err"
assert_ne "A-25: standalone uninstall.sh refused while NDM binding active" "0" "$?"
assert_file_exists "A-25: default settings intact after refused standalone uninstall" "$P3_SETTINGS"

# Remove ai NDM binding -> marker removed -> instance delete ai succeeds
p3_run_cli -i ai ndm remove --yes
assert_rc "A-25: ai ndm remove --yes exits 0" 0 "$WD_RC"
assert_file_contains "A-25: ai ndm remove emits saved=1" "$ROOT/out" "saved=1"
assert_path_gone "A-25: ai ndm.interface marker removed" "$P3_PREFIX/etc/psiphon/instances/ai/ndm.interface"

p3_run_cli instance delete ai --yes
assert_rc "A-25: instance delete ai succeeds after ndm remove" 0 "$WD_RC"

# Remove default NDM binding -> marker removed -> CLI uninstall succeeds
p3_run_cli ndm remove --yes
assert_rc "A-25: default ndm remove --yes exits 0" 0 "$WD_RC"
assert_path_gone "A-25: default ndm.interface marker removed" "$P3_PREFIX/etc/psiphon/ndm.interface"

p3_run_cli uninstall --yes
assert_rc "A-25: CLI uninstall succeeds after all NDM bindings removed" 0 "$WD_RC"

# ---------------------------------------------------------------------------
# A-25 (targeted): Legacy NDM binding WITHOUT ndm.interface marker is detected
# ---------------------------------------------------------------------------
printf '\n--- A-25 (targeted): legacy NDM ProxyN without ndm.interface blocks delete/uninstall ---\n'
prepare_ndm_root
p3_run_cli instance create ai --socks-port 10820
assert_rc "A-25 (legacy) prep: create ai exits 0" 0 "$WD_RC"

# Inject legacy v0.4.0 NDM Proxy0 (default) and Proxy1 (ai) directly into running-config WITHOUT ndm.interface!
cat >> "$ROOT/ndmc.running" <<'EOF'
interface Proxy0
    description "psiphon-keenetic (default)"
    proxy protocol socks5
    proxy upstream 127.0.0.1 10810
    up
!
interface Proxy1
    description "psiphon-keenetic (ai)"
    proxy protocol socks5
    proxy upstream 127.0.0.1 10820
    up
!
EOF
assert_path_gone "A-25 (legacy) prep: no default ndm.interface marker" "$P3_PREFIX/etc/psiphon/ndm.interface"
assert_path_gone "A-25 (legacy) prep: no ai ndm.interface marker" "$P3_PREFIX/etc/psiphon/instances/ai/ndm.interface"

# instance delete ai MUST refuse via live ndmc scan even without ndm.interface
p3_run_cli instance delete ai --yes
assert_ne "A-25 (legacy): instance delete ai refused on legacy NDM binding without marker" "0" "$WD_RC"
assert_file_exists "A-25 (legacy): ai settings intact after refused delete" \
    "$P3_PREFIX/etc/psiphon/instances/ai/settings.conf"

# CLI uninstall MUST refuse via live ndmc scan even without ndm.interface
p3_run_cli uninstall --yes
assert_ne "A-25 (legacy): CLI uninstall refused on legacy NDM binding without marker" "0" "$WD_RC"
assert_file_exists "A-25 (legacy): default settings intact after refused CLI uninstall" "$P3_SETTINGS"

# Standalone uninstall.sh MUST refuse via live ndmc scan even without ndm.interface
PSIPHON_ROOT="$ROOT" PSIPHON_NDMC_BIN="$MOCK_NDMC" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$REPO_DIR/uninstall.sh" --yes < /dev/null > "$ROOT/out" 2> "$ROOT/err"
assert_ne "A-25 (legacy): standalone uninstall.sh refused on legacy NDM binding without marker" "0" "$?"
assert_file_exists "A-25 (legacy): default settings intact after refused standalone uninstall" "$P3_SETTINGS"

# Removing legacy bindings via psiphon-ndm remove --yes works without marker and unblocks delete/uninstall
p3_run_cli -i ai ndm remove --yes
assert_rc "A-25 (legacy): ai ndm remove --yes succeeds on legacy binding" 0 "$WD_RC"
p3_run_cli instance delete ai --yes
assert_rc "A-25 (legacy): instance delete ai succeeds after legacy NDM removed" 0 "$WD_RC"

p3_run_cli ndm remove --yes
assert_rc "A-25 (legacy): default ndm remove --yes succeeds on legacy binding" 0 "$WD_RC"
p3_run_cli uninstall --yes
assert_rc "A-25 (legacy): CLI uninstall succeeds after all legacy NDM bindings removed" 0 "$WD_RC"

unset PSIPHON_NDMC_BIN
finish_tests
