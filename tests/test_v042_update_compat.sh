#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2016  # literal shell snippets in generated wrappers
# Coverage (v0.4.2): BusyBox-compatible update path (no GNU od flags),
# bootstrap/update from v0.4.0 and v0.4.1 layouts, recovery of legacy and
# interrupted transactions, corrupt archive / download-loss rollback safety,
# failed-activation retry without update loops, settings/autostart preservation
# and MIPS big/little-endian detection with stock BusyBox od.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

# Stock BusyBox 1.38 od has no GNU-only -A/-t/-j/-N options.
write_busybox_od_wrapper() {
    _wbod_dir=$1
    mkdir -p "$_wbod_dir"
    cat > "$_wbod_dir/od" <<'WRAPPER'
#!/bin/sh
real_od=${PSIPHON_TEST_REAL_OD:?}
for arg do
    case "$arg" in
        --) ;;
        -)
            echo "od: invalid option -- '-'" >&2
            exit 1
            ;;
        -*)
            flags=${arg#-}
            case "$flags" in
                *[AtjN]*)
                    echo "od: invalid option -- 'A'" >&2
                    exit 1
                    ;;
            esac
            case "$flags" in
                *[!aBbcDdeFfHhIiLlOoXxsv]*)
                    echo "od: invalid option" >&2
                    exit 1
                    ;;
            esac
            ;;
    esac
done
exec "$real_od" "$@"
WRAPPER
    chmod 755 "$_wbod_dir/od"
}

enable_busybox_od_path() {
    write_busybox_od_wrapper "$ROOT/bbod"
    PSIPHON_TEST_REAL_OD="$P3_REAL_OD"
    export PSIPHON_TEST_REAL_OD
    SAVED_PATH=$PATH
    PATH="$ROOT/bbod:$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH"
    export PATH
}

restore_path() {
    if [ -n "${SAVED_PATH:-}" ]; then
        PATH=$SAVED_PATH
        export PATH
        SAVED_PATH=""
    fi
    unset PSIPHON_TEST_REAL_OD
}

find_free_port() {
    command -v python3 >/dev/null 2>&1 || return 1
    python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}

assert_update_success() {
    _aus_desc=$1
    _aus_from=$2
    _aus_to=$3
    _aus_oldsup=$4
    _aus_oldcli=$5
    assert_rc "$_aus_desc: update exits 0" 0 "$WD_RC"
    assert_contains "$_aus_desc: reports old -> new" "$(combined_output)" \
        "updated psiphon-keenetic ${_aus_from} -> ${_aus_to}"
    assert_not_contains "$_aus_desc: no BusyBox od option error" \
        "$(combined_output)" "invalid option"
    p3_assert_current_version "$_aus_desc" "$_aus_to"
    p3_assert_installed_links "$_aus_desc" "$_aus_to"
    p3_assert_active_layout "$_aus_desc" "$_aus_to"
    assert_path_gone "$_aus_desc: transaction finalized" "$P3_LIB_DIR/.transaction"
    assert_files_equal "$_aus_desc: settings bytes preserved" \
        "$ROOT/settings.expected" "$P3_SETTINGS"
    assert_files_equal "$_aus_desc: datastore preserved" \
        "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
    assert_service_running "$_aus_desc service"
    _aus_newsup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _aus_newcli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    assert_ne "$_aus_desc: supervisor replaced" "$_aus_oldsup" "$_aus_newsup"
    assert_ne "$_aus_desc: client replaced" "$_aus_oldcli" "$_aus_newcli"
    if wait_pid_gone "$_aus_oldsup" 50; then
        pass "$_aus_desc: old supervisor stopped"
    else
        fail "$_aus_desc: old supervisor stopped"
    fi
    if wait_pid_gone "$_aus_oldcli" 50; then
        pass "$_aus_desc: old client stopped"
    else
        fail "$_aus_desc: old client stopped"
    fi
    p3_assert_no_temp_leftovers "$_aus_desc"
}

# Verify the BusyBox od wrapper itself rejects the historical GNU flags.
printf '\n--- BusyBox od regression wrapper sanity ---\n'
p3_root_new
enable_busybox_od_path
if printf '\005' | od -An -tx1 >/dev/null 2>&1; then
    fail "BusyBox od wrapper rejects GNU -An -tx1"
else
    pass "BusyBox od wrapper rejects GNU -An -tx1"
fi
if printf '\005' | od -b >/dev/null 2>&1; then
    pass "BusyBox od wrapper accepts stock -b"
else
    fail "BusyBox od wrapper accepts stock -b"
fi
restore_path

# ---------------------------------------------------------------------------
# Fresh v0.4.2 install + updates from v0.4.0 / v0.4.1 with real SOCKS5 check
# ---------------------------------------------------------------------------
if command -v nc >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    printf '\n--- v0.4.2 fresh install and v0.4.0/v0.4.1 -> v0.4.2 under BusyBox od ---\n'
    SPORT=$(find_free_port)
    assert_ne "free SOCKS test port allocated" "" "$SPORT"

    # Fresh v0.4.2
    p3_root_new
    p3_make_release 0.4.2 working
    p3_set_latest 0.4.2
    enable_busybox_od_path
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --version 0.4.2 --socks-port "$SPORT" --no-watchdog
    assert_rc "fresh v0.4.2 install under BusyBox od exits 0" 0 "$WD_RC"
    assert_not_contains "fresh v0.4.2 install has no od option error" \
        "$(combined_output)" "invalid option"
    p3_assert_current_version "fresh v0.4.2" 0.4.2
    assert_service_running "fresh v0.4.2"
    assert_file_contains "fresh v0.4.2 settings has DPI default" \
        "$P3_SETTINGS" 'DPI_PROTECTION="default"'
    p3_stop_service
    restore_path

    # v0.4.0 -> v0.4.2
    p3_root_new
    p3_make_release 0.4.0 working
    p3_make_release 0.4.2 working
    p3_set_latest 0.4.2
    enable_busybox_od_path
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --version 0.4.0 --socks-port "$SPORT" --no-watchdog
    assert_rc "v0.4.0 baseline install exits 0" 0 "$WD_RC"
    kv_set "$P3_SETTINGS" DPI_PROTECTION experimental
    kv_set "$P3_SETTINGS" AUTOSTART_ENABLED 0
    printf '# v040 sentinel\n' >> "$P3_SETTINGS"
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    printf 'sentinel-v040\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
    _old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    p3_clear_mock_logs
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_cli update --version 0.4.2
    assert_update_success "v0.4.0 -> v0.4.2" 0.4.0 0.4.2 "$_old_sup" "$_old_cli"
    assert_eq "v0.4.0 -> v0.4.2 preserves DPI_PROTECTION" "experimental" \
        "$(kv_get "$P3_SETTINGS" DPI_PROTECTION)"
    assert_eq "v0.4.0 -> v0.4.2 preserves AUTOSTART_ENABLED" "0" \
        "$(kv_get "$P3_SETTINGS" AUTOSTART_ENABLED)"
    p3_stop_service
    restore_path

    # v0.4.1 -> v0.4.2 (including v0.4.1's own update path layout)
    p3_root_new
    p3_make_release 0.4.1 working
    p3_make_release 0.4.2 working
    p3_set_latest 0.4.2
    enable_busybox_od_path
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --version 0.4.1 --socks-port "$SPORT" --no-watchdog
    assert_rc "v0.4.1 baseline install exits 0" 0 "$WD_RC"
    printf 'sentinel-v041\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    _old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    p3_clear_mock_logs
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --update --version 0.4.2
    assert_update_success "v0.4.1 -> v0.4.2" 0.4.1 0.4.2 "$_old_sup" "$_old_cli"
    p3_stop_service
    restore_path

    # Legacy v0.4.0-style transaction (version=1) left by failed 0.4.0 -> 0.4.1
    # update, then bootstrap direct installer update to 0.4.2.
    printf '\n--- interrupted legacy v0.4.0/v0.4.1 transaction -> direct v0.4.2 update ---\n'
    p3_root_new
    p3_make_release 0.4.0 working
    p3_make_release 0.4.2 working
    p3_set_latest 0.4.2
    enable_busybox_od_path
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --version 0.4.0 --socks-port "$SPORT" --no-watchdog
    assert_rc "legacy txn baseline v0.4.0 install exits 0" 0 "$WD_RC"
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    printf 'sentinel-legacy\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
    cat > "$P3_LIB_DIR/.transaction" <<'TXN'
version=1
op=update
phase=activating
from=0.4.0
to=0.4.1
backup=
was_running=1
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=0
TXN
    _old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    mkdir -p "$ROOT/tmp"
    _boot_tmp=$(mktemp -d "$ROOT/tmp/psiphon-update.XXXXXX")
    p3_clear_mock_logs
    PSIPHON_UPDATE_TMP_DIR="$_boot_tmp" PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --update --version 0.4.2
    assert_update_success "legacy interrupted txn -> v0.4.2" 0.4.0 0.4.2 "$_old_sup" "$_old_cli"
    assert_contains "legacy interrupted txn reports recovery" \
        "$(combined_output)" "recovering unfinished"
    assert_path_gone "bootstrap temp dir cleaned" "$_boot_tmp"
    p3_stop_service
    restore_path

    # v0.4.1 stuck after write_current with activating transaction; direct
    # installer must recover to 0.4.0 and then update to 0.4.2.
    printf '\n--- stuck v0.4.1 activation transaction recovery -> v0.4.2 ---\n'
    p3_root_new
    p3_make_release 0.4.0 working
    p3_make_release 0.4.1 working
    p3_make_release 0.4.2 working
    p3_set_latest 0.4.2
    enable_busybox_od_path
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --version 0.4.0 --socks-port "$SPORT" --no-watchdog
    assert_rc "stuck v041 baseline install exits 0" 0 "$WD_RC"
    cp -R "$P3_LIB_DIR/0.4.0" "$P3_LIB_DIR/0.4.1"
    printf '0.4.1\n' > "$P3_CURRENT_FILE"
    cat > "$P3_LIB_DIR/.transaction" <<'TXN'
version=2
op=update
phase=activating
from=0.4.0
to=0.4.1
backup=
was_running=1
running_instances=
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=0
TXN
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    printf 'sentinel-stuck\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
    _old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    p3_clear_mock_logs
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --update --version 0.4.2
    assert_update_success "stuck v0.4.1 txn -> v0.4.2" 0.4.0 0.4.2 "$_old_sup" "$_old_cli"
    assert_contains "stuck v0.4.1 txn recovery reported" \
        "$(combined_output)" "recovering unfinished"
    assert_path_gone "stuck v0.4.1 partial dir removed" "$P3_LIB_DIR/0.4.1"
    p3_stop_service
    restore_path

    # Rollback previous version after a v0.4.0 -> v0.4.2 update keeps data
    # and restarts the old version cleanly under BusyBox od.
    printf '\n--- previous-version rollback v0.4.2 -> v0.4.0 ---\n'
    p3_root_new
    p3_make_release 0.4.0 working
    p3_make_release 0.4.2 working
    p3_set_latest 0.4.2
    enable_busybox_od_path
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --version 0.4.0 --socks-port "$SPORT" --no-watchdog
    assert_rc "rollback baseline v0.4.0 exits 0" 0 "$WD_RC"
    printf 'sentinel-rollback\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    _old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --update --version 0.4.2
    assert_update_success "rollback prep 0.4.0 -> 0.4.2" 0.4.0 0.4.2 "$_old_sup" "$_old_cli"
    _old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_cli rollback
    assert_rc "rollback v0.4.2 -> v0.4.0 exits 0" 0 "$WD_RC"
    assert_contains "rollback reports old -> new" "$(combined_output)" "rolled back 0.4.2 -> 0.4.0"
    p3_assert_current_version "rollback to v0.4.0" 0.4.0
    p3_assert_installed_links "rollback to v0.4.0" 0.4.0
    assert_path_gone "rollback finalized transaction" "$P3_LIB_DIR/.transaction"
    assert_files_equal "rollback preserves settings" "$ROOT/settings.expected" "$P3_SETTINGS"
    assert_files_equal "rollback preserves datastore" "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
    assert_service_running "rollback service"
    _new_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _new_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    assert_ne "rollback replaces supervisor" "$_old_sup" "$_new_sup"
    assert_ne "rollback replaces client" "$_old_cli" "$_new_cli"
    p3_assert_no_temp_leftovers "rollback"
    p3_stop_service
    restore_path

    # Corrupt archive with matching checksum and download loss leave the
    # running service untouched and create no transaction.
    printf '\n--- corrupt archive and interrupted download are safe ---\n'
    p3_root_new
    p3_make_release 0.4.2 working
    p3_make_release 0.4.3 working
    p3_set_latest 0.4.3
    enable_busybox_od_path
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_install --version 0.4.2 --socks-port "$SPORT" --no-watchdog
    assert_rc "corrupt-archive baseline install exits 0" 0 "$WD_RC"
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    printf 'sentinel-corrupt\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
    _good_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _good_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    _corrupt="$P3_RELEASE_DIR/v0.4.3/psiphon-keenetic-0.4.3-aarch64.tar.gz"
    printf 'corrupted-archive-bytes\n' > "$_corrupt"
    _ch=$(p3_sha256_file "$_corrupt")
    awk -v h="$_ch" -v n="psiphon-keenetic-0.4.3-aarch64.tar.gz" '
        $2 == n { print h "  " n; next } { print }
    ' "$P3_RELEASE_DIR/v0.4.3/SHA256SUMS" > "$P3_RELEASE_DIR/v0.4.3/SHA256SUMS.tmp"
    mv -f "$P3_RELEASE_DIR/v0.4.3/SHA256SUMS.tmp" "$P3_RELEASE_DIR/v0.4.3/SHA256SUMS"
    p3_clear_mock_logs
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_cli update --version 0.4.3
    assert_ne "corrupt archive update fails" "0" "$WD_RC"
    p3_assert_current_version "corrupt archive" 0.4.2
    assert_eq "corrupt archive service supervisor untouched" "$_good_sup" \
        "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
    assert_eq "corrupt archive service client untouched" "$_good_cli" \
        "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
    assert_path_gone "corrupt archive created no transaction" "$P3_LIB_DIR/.transaction"
    p3_assert_no_temp_leftovers "corrupt archive"

    # Download interrupted mid-archive: update must fail before transaction
    p3_make_release 0.5.0 working
    p3_set_latest 0.5.0
    p3_conf_set curl_fail_match "psiphon-keenetic-0.5.0-aarch64.tar.gz"
    p3_conf_set curl_fail_rc 18
    p3_clear_mock_logs
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_cli update
    assert_ne "interrupted download update fails" "0" "$WD_RC"
    p3_assert_current_version "interrupted download" 0.4.2
    assert_eq "interrupted download supervisor untouched" "$_good_sup" \
        "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
    assert_eq "interrupted download client untouched" "$_good_cli" \
        "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
    assert_path_gone "interrupted download created no transaction" "$P3_LIB_DIR/.transaction"
    p3_assert_no_temp_leftovers "interrupted download"
    p3_conf_unset curl_fail_match
    p3_conf_unset curl_fail_rc

    # Failed activation rolls back cleanly, then retry succeeds once.
    printf '\n--- failed activation rollback and retry ---\n'
    p3_make_release 0.6.0 broken
    p3_set_latest 0.6.0
    _good_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _good_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    p3_clear_mock_logs
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_cli update
    assert_ne "broken 0.6.0 update fails" "0" "$WD_RC"
    assert_contains "broken 0.6.0 rolled back" "$(combined_output)" "rolled back to 0.4.2"
    p3_assert_current_version "broken 0.6.0 rollback" 0.4.2
    assert_path_gone "broken 0.6.0 created no leftover transaction" "$P3_LIB_DIR/.transaction"
    assert_service_running "broken 0.6.0 rollback service"
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    printf 'sentinel-corrupt\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
    _good_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _good_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    p3_make_release 0.6.0 working
    p3_set_latest 0.6.0
    p3_clear_mock_logs
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 PSIPHON_FAKE_SOCKS5=1 \
        p3_run_cli update
    assert_update_success "retry fixed 0.6.0" 0.4.2 0.6.0 "$_good_sup" "$_good_cli"
    assert_eq "single retry downloads install.sh once" "1" \
        "$(count_in_file "$P3_MOCKCONF/curl.log" "/download/v0.6.0/install.sh")"
    p3_stop_service
    restore_path
else
    printf '\n--- skipping real SOCKS5 update scenarios (need nc + python3) ---\n'
fi

# ---------------------------------------------------------------------------
# MIPS endianness detection through stock BusyBox od -b (no GNU flags)
# ---------------------------------------------------------------------------
printf '\n--- MIPS architecture detection under BusyBox od ---\n'
for _endian_pair in "mipsel:001:1" "mips:002:2"; do
    _arch=${_endian_pair%%:*}
    _rest=${_endian_pair#*:}
    _oct=${_rest%%:*}
    _dec=${_rest#*:}
    p3_root_new
    p3_make_release 0.4.2 working
    p3_set_latest 0.4.2
    p3_conf_set uname_m mips
    p3_conf_set opkg_arch_output "arch x86_64 10"
    p3_conf_set od_byte "$_dec"
    mkdir -p "$P3_PREFIX/bin"
    if [ "$_dec" = "1" ]; then
        printf '\177ELF\001\001\001\001\001\001\001\001' > "$P3_PREFIX/bin/opkg"
    else
        printf '\177ELF\001\002\001\001\001\001\001\001' > "$P3_PREFIX/bin/opkg"
    fi
    chmod 644 "$P3_PREFIX/bin/opkg"
    p3_clear_mock_logs
    # mockbin first: its od rejects GNU -A/-t/-j/-N and prints the configured
    # octal byte for BusyBox-style -b requests.
    p3_run_install --version 0.4.2 --no-watchdog
    assert_rc "mips od-byte=$_oct ($_arch) install exits 0" 0 "$WD_RC"
    assert_contains "mips od-byte=$_oct selects $_arch" "$(combined_output)" \
        "installed psiphon-keenetic 0.4.2 ($_arch)"
    assert_file_contains "mips od-byte=$_oct manifest ARCH=$_arch" \
        "$P3_LIB_DIR/0.4.2/manifest" "ARCH=$_arch"
    assert_file_contains "mips od-byte=$_oct used BusyBox od -b" \
        "$P3_MOCKCONF/od.log" "args=-b"
    assert_file_not_contains "mips od-byte=$_oct used no GNU od flags" \
        "$P3_MOCKCONF/od.log" "-A"
    p3_stop_service
done

# When the CI minimal job requires real stock BusyBox od, assert that.
if [ "${PSIPHON_REQUIRE_BUSYBOX_OD:-0}" = "1" ]; then
    # Keenetic uses the default BusyBox od build (no ENABLE_DESKTOP): options
    # -A/-t/-j/-N are unavailable and the original v0.4.1 `od -An` failed.
    # Some distro BusyBox builds (e.g. Alpine) enable desktop options; either
    # way `od -b` must work and our wrapper always enforces the default build.
    _bb_od_oct=$(printf '\005\000' | "$P3_REAL_OD" -b 2>/dev/null | awk 'NF > 1 {
        for (i = 2; i <= NF; i++) {
            if ($i ~ /^[0-7][0-7][0-7]$/) printf "%s", $i
        }
    }')
    assert_eq "PSIPHON_REQUIRE_BUSYBOX_OD: real BusyBox od -b parses SOCKS5 reply" \
        "005000" "$_bb_od_oct"
    if "$P3_REAL_OD" -An -tx1 </dev/null >/dev/null 2>&1; then
        pass "PSIPHON_REQUIRE_BUSYBOX_OD: distro BusyBox has desktop od; wrapper still enforces default Keenetic build"
    else
        pass "PSIPHON_REQUIRE_BUSYBOX_OD: reproduced original GNU od -An rejection on stock BusyBox"
    fi
    if "$P3_REAL_OD" --help 2>&1 | grep -F "BusyBox" >/dev/null 2>&1 || \
       [ "$(readlink -f "$P3_REAL_OD" 2>/dev/null || true)" = "/bin/busybox" ] || \
       [ "$(readlink -f "$P3_REAL_OD" 2>/dev/null || true)" = "/usr/bin/busybox" ]; then
        pass "PSIPHON_REQUIRE_BUSYBOX_OD: od resolves to stock BusyBox"
    else
        fail "PSIPHON_REQUIRE_BUSYBOX_OD: od is not stock BusyBox ($P3_REAL_OD)"
    fi
fi

finish_tests
