#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2016  # literal shell/python snippets
# Coverage (v0.4.3): Keenetic/Netcraze stock-BusyBox compatibility gate and
# end-to-end helper-backed SOCKS5 readiness:
#   - reproduces v0.4.1 GNU `od` and v0.4.2 `nc -w`/`timeout` failures;
#   - restricted PATH (nc only IP PORT, no timeout, no GNU od options, no GNU
#     coreutils; BusyBox applets when available);
#   - fresh v0.4.3 install, v0.4.0/v0.4.1/v0.4.2 -> v0.4.3 updates with old
#     installed versions lacking psiphon-probe;
#   - stuck 0.4.0 -> 0.4.2 activating transaction bootstrap recovery;
#   - failed activation rollback using staged helper;
#   - rollback to actually non-working service restores current version;
#   - multi-instance update and user data/DPI preservation;
#   - slow client start, hung SOCKS5 server, invalid SOCKS5 reply;
#   - missing/incompatible/corrupt helper and manifest integrity failures;
#   - no WAN internet dependency for local readiness;
#   - direct health helper negative tests.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

find_free_port() {
    python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}

KBROOT=$(mktemp -d "$TEST_BASE/kbenv.XXXXXX") || exit 1
ALL_ROOTS="$ALL_ROOTS $KBROOT"
KB_BIN="$KBROOT/kb-bin"
KB_MINSYS="$KBROOT/minsys"
KB_NC_LOG="$KBROOT/nc.log"
KB_OD_LOG="$KBROOT/od.log"
mkdir -p "$KB_BIN" "$KB_MINSYS"
KB_REAL_OD=$(PATH="$BASE_PATH" command -v od 2>/dev/null || printf '/usr/bin/od')
KB_REAL_PYTHON3=$(PATH="$BASE_PATH" command -v python3 2>/dev/null || true)

cat > "$KB_BIN/nc" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "${KB_NC_LOG:-/dev/null}"
case "${1:-}" in
    -*)
        echo "nc: invalid option -- '${1#-}'" >&2
        exit 1
        ;;
esac
echo "nc: network access disabled in minimal Keenetic profile" >&2
exit 1
EOF
chmod 755 "$KB_BIN/nc"

cat > "$KB_BIN/od" <<EOF
#!/bin/sh
for _arg do
    case "\$_arg" in
        --)
            ;;
        -)
            ;;
        -*)
            _flags=\${_arg#-}
            case "\$_flags" in
                *[AtjN]*)
                    echo "od: invalid option -- '\${_flags%%[!AtjN]*}'" >&2
                    exit 1
                    ;;
            esac
            case "\$_flags" in
                *[!aBbcDdeFfHhIiLlOoXxsv]*)
                    echo "od: invalid option" >&2
                    exit 1
                    ;;
            esac
            ;;
    esac
done
printf '%s\n' "\$*" >> "\${KB_OD_LOG:-/dev/null}"
exec "$KB_REAL_OD" "\$@"
EOF
chmod 755 "$KB_BIN/od"

# Build a restricted PATH. On Alpine/CI (PSIPHON_REQUIRE_KEENETIC_BUSYBOX=1)
# every utility is a symlink to the stock BusyBox binary. On developer
# machines without BusyBox, symlinks to allowed host utilities are used while
# the nc/od wrappers and absent timeout still enforce the Keenetic contract.
KB_BUSYBOX=$(PATH="$BASE_PATH" command -v busybox 2>/dev/null || true)
if [ -z "$KB_BUSYBOX" ] && [ -x /bin/busybox ]; then
    KB_BUSYBOX=/bin/busybox
fi
if [ "${PSIPHON_REQUIRE_KEENETIC_BUSYBOX:-0}" = "1" ]; then
    if [ -z "$KB_BUSYBOX" ] || [ ! -x "$KB_BUSYBOX" ]; then
        echo "compat test: BusyBox is required in this CI profile" >&2
        exit 1
    fi
fi
KB_APPLETS="awk basename cat chmod cmp cp cut date dd df diff dirname du env expr false find grep gzip gunzip head hostname id install ln ls mkdir mktemp mv ps pwd readlink rm rmdir sed sh sha256sum shasum sleep sort stat sync tail tar tee touch tr true uname uniq wc xargs yes zcat"
for _kb_tool in $KB_APPLETS; do
    case "$_kb_tool" in
        od|nc|timeout) continue ;;
    esac
    if [ -n "$KB_BUSYBOX" ]; then
        ln -sf "$KB_BUSYBOX" "$KB_MINSYS/$_kb_tool" 2>/dev/null || true
    else
        _kb_real=$(PATH="$BASE_PATH" command -v "$_kb_tool" 2>/dev/null || true)
        [ -n "$_kb_real" ] && ln -sf "$_kb_real" "$KB_MINSYS/$_kb_tool" 2>/dev/null || true
    fi
done
if [ -n "$KB_REAL_PYTHON3" ]; then
    ln -sf "$KB_REAL_PYTHON3" "$KB_MINSYS/python3"
fi
if [ -z "$KB_BUSYBOX" ]; then
    _kb_openssl=$(PATH="$BASE_PATH" command -v openssl 2>/dev/null || true)
    [ -n "$_kb_openssl" ] && ln -sf "$_kb_openssl" "$KB_MINSYS/openssl"
fi

kb_enable_minimal_path() {
    export KB_NC_LOG KB_OD_LOG
    KB_SAVED_PATH=$PATH
    PATH="$KB_BIN:$P3_MOCKBIN:$P3_MOCKCURLBIN:$KB_MINSYS"
    export PATH
    if command -v timeout >/dev/null 2>&1; then
        fail "minimal Keenetic PATH unexpectedly contains timeout"
    fi
}

kb_restore_path() {
    if [ -n "${KB_SAVED_PATH:-}" ]; then
        PATH=$KB_SAVED_PATH
        export PATH
        KB_SAVED_PATH=""
    fi
}

kb_assert_forbidden_tools_unused() {
    _desc=$1
    if [ -s "$KB_NC_LOG" ]; then
        fail "$_desc: nc was invoked ($(tr '\n' ' ' < "$KB_NC_LOG"))"
    else
        pass "$_desc: nc never invoked"
    fi
    if [ -s "$KB_OD_LOG" ]; then
        fail "$_desc: od was invoked ($(tr '\n' ' ' < "$KB_OD_LOG"))"
    else
        pass "$_desc: od never invoked for aarch64 readiness"
    fi
}

kb_assert_probe_installed() {
    _desc=$1
    _ver=$2
    _probe="$P3_LIB_DIR/$_ver/sbin/psiphon-probe"
    if [ -x "$_probe" ] && "$_probe" --version 2>/dev/null | grep -F -q 'ops=socks5-check-v1'; then
        pass "$_desc: bundled psiphon-probe present and compatible"
    else
        fail "$_desc: bundled psiphon-probe missing or incompatible"
    fi
    assert_symlink_to "$_desc: /opt/sbin/psiphon-probe link" \
        "$P3_PREFIX/sbin/psiphon-probe" "$_probe"
}

kb_strip_probe_from_installed() {
    _ver=$1
    rm -f "$P3_LIB_DIR/$_ver/sbin/psiphon-probe"
    if [ -L "$P3_PREFIX/sbin/psiphon-probe" ]; then
        rm -f "$P3_PREFIX/sbin/psiphon-probe"
    fi
    if [ -f "$P3_LIB_DIR/$_ver/manifest" ]; then
        awk '!/^PSIPHON_PROBE_SHA256=/' "$P3_LIB_DIR/$_ver/manifest" > "$P3_LIB_DIR/$_ver/manifest.tmp"
        mv -f "$P3_LIB_DIR/$_ver/manifest.tmp" "$P3_LIB_DIR/$_ver/manifest"
    fi
}

kb_refresh_release_sums() {
    _ver=$1
    _dir="$P3_RELEASE_DIR/v$_ver"
    : > "$_dir/SHA256SUMS"
    for _arch in aarch64 armv7 mipsel mips; do
        _base="psiphon-keenetic-${_ver}-${_arch}.tar.gz"
        if [ -f "$_dir/$_base" ]; then
            _h=$(p3_sha256_file "$_dir/$_base") || return 1
            printf '%s  %s\n' "$_h" "$_base" >> "$_dir/SHA256SUMS"
        fi
    done
    _h=$(p3_sha256_file "$_dir/install.sh") || return 1
    printf '%s  install.sh\n' "$_h" >> "$_dir/SHA256SUMS"
    _h=$(p3_sha256_file "$_dir/VERSION") || return 1
    printf '%s  VERSION\n' "$_h" >> "$_dir/SHA256SUMS"
    return 0
}

# mutate mode: missing-probe | corrupt-probe | incompatible-probe | missing-manifest-hash
kb_mutate_release_archive() {
    _ver=$1
    _mode=$2
    _ar="$P3_RELEASE_DIR/v$_ver/psiphon-keenetic-${_ver}-aarch64.tar.gz"
    _td=$(mktemp -d "$ROOT/repack.XXXXXX")
    PATH="$BASE_PATH" tar -xzf "$_ar" -C "$_td" || return 1
    _root="$_td/psiphon-keenetic-${_ver}-aarch64"
    case "$_mode" in
        missing-probe)
            rm -f "$_root/sbin/psiphon-probe"
            ;;
        corrupt-probe)
            printf '\n# corrupted trailing bytes\n' >> "$_root/sbin/psiphon-probe"
            ;;
        incompatible-probe)
            cat > "$_root/sbin/psiphon-probe" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--version" ]; then
    printf 'psiphon-probe 0.4.0 (uTLS+HTTP/2, SOCKS5-only, tls-h2-only)\n'
    exit 0
fi
exit 5
EOF
            chmod 755 "$_root/sbin/psiphon-probe"
            _ph=$(p3_sha256_file "$_root/sbin/psiphon-probe") || return 1
            awk -v h="$_ph" '
                /^PSIPHON_PROBE_SHA256=/ { print "PSIPHON_PROBE_SHA256=" h; next }
                { print }
            ' "$_root/manifest" > "$_root/manifest.tmp"
            mv -f "$_root/manifest.tmp" "$_root/manifest"
            ;;
        missing-manifest-hash)
            awk '!/^PSIPHON_PROBE_SHA256=/' "$_root/manifest" > "$_root/manifest.tmp"
            mv -f "$_root/manifest.tmp" "$_root/manifest"
            ;;
        *)
            echo "kb_mutate_release_archive: unknown mode $_mode" >&2
            return 1
            ;;
    esac
    rm -f "$_ar"
    (cd "$_td" && COPYFILE_DISABLE=1 PATH="$BASE_PATH" tar -czf "$_ar" "psiphon-keenetic-${_ver}-aarch64") || return 1
    rm -rf "$_td"
    kb_refresh_release_sums "$_ver" || return 1
    return 0
}

kb_fresh_root_and_releases() {
    _old=$1
    _new=$2
    p3_root_new
    [ -n "$_old" ] && p3_make_release "$_old" working
    p3_make_release "$_new" working
    p3_set_latest "$_new"
}

# ---------------------------------------------------------------------------
# 0. Static compatibility gate + reproduction of historical failures
# ---------------------------------------------------------------------------
printf '\n--- static compatibility gate + historical failure reproduction ---\n'
if sh "$REPO_DIR/tests/compat_gate.sh" > "$KBROOT/gate.out" 2>&1; then
    pass "compatibility gate passes on production scripts"
else
    fail "compatibility gate failed: $(cat "$KBROOT/gate.out")"
fi

kb_enable_minimal_path
assert_eq "timeout is absent in minimal Keenetic PATH" "" "$(command -v timeout 2>/dev/null || true)"
if printf '\005' | od -An -tx1 >/dev/null 2>&1; then
    fail "v0.4.1 regression: GNU od -An -tx1 must fail under minimal od wrapper"
else
    pass "v0.4.1 regression reproduced: GNU od -An -tx1 fails"
fi
if (printf '\005\001\000'; sleep 1) | nc -w 2 127.0.0.1 10810 >/dev/null 2>&1; then
    fail "v0.4.2 regression: BusyBox nc must reject -w"
else
    pass "v0.4.2 regression reproduced: nc -w fails"
fi
if (printf '\005\001\000'; sleep 1) | timeout 2 nc 127.0.0.1 10810 >/dev/null 2>&1; then
    fail "v0.4.2 regression: timeout command must be unavailable"
else
    pass "v0.4.2 regression reproduced: timeout command unavailable"
fi

# Start a local SOCKS5 responder and prove the exact v0.4.2 readiness snippet
# fails while the helper succeeds against the same listener.
_hist_port=$(find_free_port)
python3 - "$_hist_port" <<'PY' >/dev/null 2>&1 &
import socket, sys, threading
port = int(sys.argv[1])
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(8)
def handle(c):
    try:
        d = c.recv(3)
        if d == b"\x05\x01\x00":
            c.sendall(b"\x05\x00")
    finally:
        c.close()
for _ in range(8):
    c, _ = s.accept()
    threading.Thread(target=handle, args=(c,), daemon=True).start()
PY
_hist_pid=$!
sleep 0.4
_old_out="$( (printf '\005\001\000'; sleep 1) | timeout 2 nc 127.0.0.1 "$_hist_port" 2>/dev/null | dd bs=1 count=2 2>/dev/null | od -b 2>/dev/null )"
_old_rc=$?
if [ "$_old_rc" -eq 0 ]; then
    if [ "$_old_out" = "005000" ]; then
        fail "historical v0.4.2 readiness snippet unexpectedly succeeded"
    else
        pass "historical v0.4.2 readiness snippet failed under minimal PATH"
    fi
else
    pass "historical v0.4.2 readiness snippet failed under minimal PATH"
fi
_HEALTH_FN="$KBROOT/health-fn.sh"
awk '/^# >>> psiphon-health/,/^# <<< psiphon-health/' "$REPO_DIR/install.sh" > "$_HEALTH_FN"
# shellcheck disable=SC2016  # $1/$2 expand inside subshell
_hist_helper="${PSIPHON_TEST_PROBE_BIN:-$REPO_DIR/tests/mock-psiphon-probe.sh}"
_hist_detail=$("$TEST_SHELL_BIN" -c \
    '. "$1"; health_socks5_check "$2" "$3" 2; rc=$?; printf "rc=%s %s\n" "$rc" "$HEALTH_SOCKS_DETAIL"' sh "$_HEALTH_FN" \
    "$_hist_helper" "$_hist_port" 2>&1)
if [ "${_hist_detail#rc=0 }" != "$_hist_detail" ]; then
    pass "helper-backed health_socks5_check accepts the same local listener"
else
    fail "helper-backed health_socks5_check failed against valid local SOCKS5 listener ($_hist_detail)"
fi
kill "$_hist_pid" 2>/dev/null || true
wait "$_hist_pid" 2>/dev/null || true

# Helper missing / incompatible / hanging must fail closed (never pass).
if "$TEST_SHELL_BIN" -c '. "$1"; health_socks5_check /nonexistent/psiphon-probe 10810 1' sh "$_HEALTH_FN"; then
    fail "missing helper must not pass readiness"
else
    pass "missing helper fails closed"
fi
cat > "$ROOT/old-probe" <<'EOF'
#!/bin/sh
echo "psiphon-probe 0.4.2 (uTLS+HTTP/2, SOCKS5-only, tls-h2-only)"
EOF
chmod 755 "$ROOT/old-probe"
if "$TEST_SHELL_BIN" -c '. "$1"; health_socks5_check "$2" 10810 1' sh "$_HEALTH_FN" "$ROOT/old-probe"; then
    fail "incompatible helper must not pass readiness"
else
    pass "incompatible helper fails closed"
fi
cat > "$ROOT/hang-probe" <<'EOF'
#!/bin/sh
case "${1:-}" in
    --version) echo "psiphon-probe test (ops=socks5-check-v1)"; exit 0 ;;
    *) sleep 30 ;;
esac
EOF
chmod 755 "$ROOT/hang-probe"
_hang_start=$(date +%s)
if "$TEST_SHELL_BIN" -c '. "$1"; health_socks5_check "$2" 10810 1' sh "$_HEALTH_FN" "$ROOT/hang-probe"; then
    fail "hanging helper must not pass readiness"
else
    _hang_elapsed=$(( $(date +%s) - _hang_start ))
    assert_num_le "hanging helper is bounded by shell watchdog" "$_hang_elapsed" 8
fi
cat > "$ROOT/hang-version-probe" <<'EOF'
#!/bin/sh
sleep 30
EOF
chmod 755 "$ROOT/hang-version-probe"
_hv_start=$(date +%s)
if "$TEST_SHELL_BIN" -c '. "$1"; health_socks5_check "$2" 10810 1' sh "$_HEALTH_FN" "$ROOT/hang-version-probe"; then
    fail "helper hanging on --version must not pass readiness"
else
    _hv_elapsed=$(( $(date +%s) - _hv_start ))
    assert_num_le "helper --version capability probe is bounded" "$_hv_elapsed" 8
fi
rm -f "$KB_NC_LOG" "$KB_OD_LOG"

# ---------------------------------------------------------------------------
# 1. Fresh v0.4.3 install in minimal BusyBox profile
# ---------------------------------------------------------------------------
printf '\n--- fresh v0.4.3 install in minimal Keenetic profile ---\n'
_SPORT=$(find_free_port)
p3_root_new
p3_make_release 0.4.3 working
p3_set_latest 0.4.3
kb_enable_minimal_path
rm -f "$KB_NC_LOG" "$KB_OD_LOG"
p3_run_install --version 0.4.3 --socks-port "$_SPORT" --no-watchdog
assert_rc "fresh v0.4.3 install exits 0" 0 "$WD_RC"
assert_contains "fresh v0.4.3 reports installed version" "$(combined_output)" \
    "installed psiphon-keenetic 0.4.3 (aarch64)"
p3_assert_current_version "fresh v0.4.3" 0.4.3
p3_assert_installed_links "fresh v0.4.3" 0.4.3
p3_assert_active_layout "fresh v0.4.3" 0.4.3
kb_assert_probe_installed "fresh v0.4.3" 0.4.3
assert_service_running "fresh v0.4.3"
kb_assert_forbidden_tools_unused "fresh v0.4.3"
p3_stop_service
kb_restore_path

# ---------------------------------------------------------------------------
# 2. Updates from v0.4.0 / v0.4.1 / v0.4.2 (installed versions without helper)
# ---------------------------------------------------------------------------
for _old_ver in 0.4.0 0.4.1 0.4.2; do
    printf '\n--- v%s -> v0.4.3 without installed helper ---\n' "$_old_ver"
    _PORT=$(find_free_port)
    kb_fresh_root_and_releases "$_old_ver" 0.4.3
    kb_enable_minimal_path
    p3_run_install --version "$_old_ver" --socks-port "$_PORT" --no-watchdog
    assert_rc "v$_old_ver baseline install exits 0" 0 "$WD_RC"
    kb_strip_probe_from_installed "$_old_ver"
    kv_set "$P3_SETTINGS" AUTOSTART_ENABLED 0
    kv_set "$P3_SETTINGS" DPI_PROTECTION experimental
    printf '# user-settings-sentinel-%s\n' "$_old_ver" >> "$P3_SETTINGS"
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    printf 'datastore-%s\n' "$_old_ver" > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/data.expected"
    _old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    rm -f "$KB_NC_LOG" "$KB_OD_LOG"
    PSIPHON_READINESS_TIMEOUT_SEC=20 HTTP_PROXY=http://127.0.0.1:1 HTTPS_PROXY=http://127.0.0.1:1 ALL_PROXY=http://127.0.0.1:1 \
        p3_run_install --update --version 0.4.3
    assert_rc "v$_old_ver -> v0.4.3 update exits 0" 0 "$WD_RC"
    assert_contains "v$_old_ver -> v0.4.3 reports update" "$(combined_output)" \
        "updated psiphon-keenetic $_old_ver -> 0.4.3"
    p3_assert_current_version "v$_old_ver -> v0.4.3" 0.4.3
    p3_assert_installed_links "v$_old_ver -> v0.4.3" 0.4.3
    kb_assert_probe_installed "v$_old_ver -> v0.4.3" 0.4.3
    assert_path_gone "v$_old_ver -> v0.4.3 transaction finalized" "$P3_LIB_DIR/.transaction"
    assert_files_equal "v$_old_ver -> v0.4.3 preserves settings" \
        "$ROOT/settings.expected" "$P3_SETTINGS"
    assert_eq "v$_old_ver -> v0.4.3 preserves DPI experimental" "experimental" \
        "$(kv_get "$P3_SETTINGS" DPI_PROTECTION)"
    assert_eq "v$_old_ver -> v0.4.3 preserves AUTOSTART_ENABLED=0" "0" \
        "$(kv_get "$P3_SETTINGS" AUTOSTART_ENABLED)"
    assert_files_equal "v$_old_ver -> v0.4.3 preserves datastore" \
        "$ROOT/data.expected" "$P3_DATA_DIR/sentinel.txt"
    assert_service_running "v$_old_ver -> v0.4.3"
    assert_ne "v$_old_ver -> v0.4.3 replaces supervisor" "$_old_sup" \
        "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
    assert_ne "v$_old_ver -> v0.4.3 replaces client" "$_old_cli" \
        "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
    kb_assert_forbidden_tools_unused "v$_old_ver -> v0.4.3"
    p3_stop_service
    kb_restore_path
done

# Stopped-service update stays stopped.
printf '\n--- stopped-service update preserves stopped state ---\n'
_S2PORT=$(find_free_port)
kb_fresh_root_and_releases 0.4.2 0.4.3
kb_enable_minimal_path
p3_run_install --version 0.4.2 --socks-port "$_S2PORT" --no-watchdog
assert_rc "stopped-update baseline install exits 0" 0 "$WD_RC"
kb_strip_probe_from_installed 0.4.2
p3_stop_service
p3_run_install --update --version 0.4.3
assert_rc "stopped-service update exits 0" 0 "$WD_RC"
p3_assert_current_version "stopped-service update" 0.4.3
assert_service_stopped "stopped-service update remains stopped"
kb_assert_probe_installed "stopped-service update" 0.4.3
kb_restore_path
p3_stop_service

# ---------------------------------------------------------------------------
# 3. Exact stuck transaction 0.4.0 -> 0.4.2 -> bootstrap update to v0.4.3
# ---------------------------------------------------------------------------
printf '\n--- stuck 0.4.0 -> 0.4.2 activating transaction bootstrap to v0.4.3 ---\n'
_STUCK_PORT=$(find_free_port)
p3_root_new
p3_make_release 0.4.0 working
p3_make_release 0.4.3 working
p3_set_latest 0.4.3
kb_enable_minimal_path
p3_run_install --version 0.4.0 --socks-port "$_STUCK_PORT" --no-watchdog
assert_rc "stuck baseline v0.4.0 install exits 0" 0 "$WD_RC"
kb_strip_probe_from_installed 0.4.0
printf '# stuck-settings\n' >> "$P3_SETTINGS"
cp "$P3_SETTINGS" "$ROOT/settings.expected"
printf 'stuck-datastore\n' > "$P3_DATA_DIR/sentinel.txt"
cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/data.expected"
# Partial aborted 0.4.2 directory left by the failed real transaction.
mkdir -p "$P3_LIB_DIR/0.4.2/sbin"
printf 'partial-042\n' > "$P3_LIB_DIR/0.4.2/partial-marker"
cat > "$P3_LIB_DIR/.transaction" <<'TXN'
version=2
op=update
phase=activating
from=0.4.0
to=0.4.2
backup=
was_running=1
running_instances=
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=0
TXN
p3_run_install --update --version 0.4.3
assert_rc "stuck transaction bootstrap to v0.4.3 exits 0" 0 "$WD_RC"
_comb=$(combined_output)
assert_contains "stuck transaction reports recovery" "$_comb" "recovering unfinished update transaction"
assert_contains "stuck transaction restores 0.4.0" "$_comb" "recovered and restarted 0.4.0"
assert_contains "stuck transaction notes legacy readiness unverified" "$_comb" \
    "legacy transaction recovery has no compatible SOCKS5 helper"
assert_contains "stuck transaction updates to v0.4.3" "$_comb" \
    "updated psiphon-keenetic 0.4.0 -> 0.4.3"
p3_assert_current_version "stuck transaction bootstrap" 0.4.3
assert_path_gone "stuck transaction file finalized" "$P3_LIB_DIR/.transaction"
assert_path_gone "stuck partial 0.4.2 target removed" "$P3_LIB_DIR/0.4.2"
assert_files_equal "stuck transaction preserves settings" "$ROOT/settings.expected" "$P3_SETTINGS"
assert_files_equal "stuck transaction preserves datastore" "$ROOT/data.expected" "$P3_DATA_DIR/sentinel.txt"
assert_service_running "stuck transaction bootstrap service"
kb_assert_probe_installed "stuck transaction bootstrap" 0.4.3
kb_assert_forbidden_tools_unused "stuck transaction bootstrap"
p3_stop_service
kb_restore_path

# New-generation recovery with a missing helper must fail closed and preserve
# the transaction instead of silently claiming service viability.
printf '\n--- new-version recovery without helper fails closed ---\n'
_NH_PORT=$(find_free_port)
p3_root_new
p3_make_release 0.4.3 working
p3_set_latest 0.4.3
kb_enable_minimal_path
p3_run_install --version 0.4.3 --socks-port "$_NH_PORT" --no-watchdog
assert_rc "missing-helper recovery baseline exits 0" 0 "$WD_RC"
rm -f "$P3_LIB_DIR/0.4.3/sbin/psiphon-probe" "$P3_PREFIX/sbin/psiphon-probe"
cat > "$P3_LIB_DIR/.transaction" <<'TXN'
version=2
op=update
phase=activating
from=0.4.3
to=0.9.0
backup=
was_running=1
running_instances=
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=0
TXN
p3_run_install --update --version 0.4.3
assert_ne "missing-helper recovery fails closed" "0" "$WD_RC"
assert_contains "missing-helper recovery explains unavailable helper" "$(combined_output)" \
    "compatible SOCKS5 helper unavailable"
assert_file_exists "missing-helper recovery preserves transaction" "$P3_LIB_DIR/.transaction"
assert_not_contains "missing-helper recovery does not claim success" "$(combined_output)" \
    "recovered and restarted"
p3_stop_service
kb_restore_path

# ---------------------------------------------------------------------------
# 4. Failed activation rollback using staged helper (old version lacks helper)
# ---------------------------------------------------------------------------
printf '\n--- failed activation rollback with staged helper ---\n'
_FAIL_PORT=$(find_free_port)
p3_root_new
p3_make_release 0.4.2 working
p3_make_release 0.4.3 broken
p3_set_latest 0.4.3
kb_enable_minimal_path
p3_run_install --version 0.4.2 --socks-port "$_FAIL_PORT" --no-watchdog
assert_rc "failed-activation baseline v0.4.2 exits 0" 0 "$WD_RC"
kb_strip_probe_from_installed 0.4.2
printf 'rollback-data\n' > "$P3_DATA_DIR/sentinel.txt"
cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/data.expected"
cp "$P3_SETTINGS" "$ROOT/settings.expected"
PSIPHON_READINESS_TIMEOUT_SEC=20 p3_run_install --update --version 0.4.3
assert_rc "failed activation exits nonzero" 1 "$WD_RC"
_comb=$(combined_output)
assert_contains "failed activation reports detailed readiness failure" "$_comb" \
    "readiness check failed"
assert_contains "failed activation diagnostics include stage" "$_comb" "stage=state"
assert_contains "failed activation diagnostics include supervisor_pid" "$_comb" "supervisor_pid="
assert_contains "failed activation diagnostics include generation" "$_comb" "generation="
assert_contains "failed activation diagnostics include helper" "$_comb" "helper="
assert_contains "failed activation rolls back via staged helper" "$_comb" \
    "rolled back to 0.4.2"
p3_assert_current_version "failed activation rollback" 0.4.2
assert_path_gone "failed activation removes new 0.4.3 dir" "$P3_LIB_DIR/0.4.3"
assert_path_gone "failed activation finalizes transaction" "$P3_LIB_DIR/.transaction"
assert_files_equal "failed activation preserves settings" "$ROOT/settings.expected" "$P3_SETTINGS"
assert_files_equal "failed activation preserves datastore" "$ROOT/data.expected" "$P3_DATA_DIR/sentinel.txt"
assert_service_running "failed activation rollback service"
p3_stop_service
kb_restore_path

# ---------------------------------------------------------------------------
# 5. Negative SOCKS5 replies / hang and slow start
# ---------------------------------------------------------------------------
for _mode in socks_http socks_hang; do
    printf '\n--- target service mode %s fails readiness and rolls back ---\n' "$_mode"
    _NEG_PORT=$(find_free_port)
    p3_root_new
    p3_make_release 0.4.3 working
    p3_make_release 0.5.0 "$_mode"
    p3_set_latest 0.5.0
    kb_enable_minimal_path
    p3_run_install --version 0.4.3 --socks-port "$_NEG_PORT" --no-watchdog
    assert_rc "$_mode baseline v0.4.3 install exits 0" 0 "$WD_RC"
    PSIPHON_READINESS_TIMEOUT_SEC=20 p3_run_install --update --version 0.5.0
    assert_rc "$_mode update fails" 1 "$WD_RC"
    _comb=$(combined_output)
    assert_contains "$_mode diagnostics identify SOCKS5 stage" "$_comb" "stage=socks5"
    if [ "$_mode" = "socks_hang" ]; then
        assert_contains "$_mode diagnostics identify timeout" "$_comb" "socks5-read-timeout"
    else
        assert_contains "$_mode diagnostics identify bad SOCKS5 version" "$_comb" "socks5-bad-version"
    fi
    assert_contains "$_mode rolls back to 0.4.3" "$_comb" "rolled back to 0.4.3"
    p3_assert_current_version "$_mode rollback" 0.4.3
    assert_service_running "$_mode rollback service"
    assert_path_gone "$_mode transaction finalized" "$P3_LIB_DIR/.transaction"
    p3_stop_service
    kb_restore_path
done

printf '\n--- slow client start succeeds within readiness window ---\n'
_SLOW_PORT=$(find_free_port)
p3_root_new
p3_make_release 0.4.3 working
p3_make_release 0.6.0 slow_start
p3_set_latest 0.6.0
kb_enable_minimal_path
p3_run_install --version 0.4.3 --socks-port "$_SLOW_PORT" --no-watchdog
assert_rc "slow-start baseline install exits 0" 0 "$WD_RC"
PSIPHON_READINESS_TIMEOUT_SEC=20 p3_run_install --update --version 0.6.0
assert_rc "slow-start update succeeds" 0 "$WD_RC"
p3_assert_current_version "slow-start update" 0.6.0
assert_service_running "slow-start service"
assert_path_gone "slow-start transaction finalized" "$P3_LIB_DIR/.transaction"
p3_stop_service
kb_restore_path

# ---------------------------------------------------------------------------
# 6. Multi-instance update + data/settings preservation
# ---------------------------------------------------------------------------
printf '\n--- multi-instance update preserves profiles and data ---\n'
_MI_PORT=$(find_free_port)
_MI_PORT2=$(find_free_port)
kb_fresh_root_and_releases 0.4.2 0.4.3
kb_enable_minimal_path
p3_run_install --version 0.4.2 --socks-port "$_MI_PORT" --no-watchdog
assert_rc "multi-instance baseline exits 0" 0 "$WD_RC"
kb_strip_probe_from_installed 0.4.2
p3_run_cli instance create ai --socks-port "$_MI_PORT2" --autostart 0
assert_rc "multi-instance create ai exits 0" 0 "$WD_RC"
p3_run_cli -i ai start
assert_rc "multi-instance start ai exits 0" 0 "$WD_RC"
_AI_SETTINGS="$P3_PREFIX/etc/psiphon/instances/ai/settings.conf"
_AI_DATA="$P3_PREFIX/var/lib/psiphon/instances/ai/data"
printf '# instance-user-setting\n' >> "$_AI_SETTINGS"
printf 'ai-datastore\n' > "$_AI_DATA/sentinel.txt"
cp "$_AI_SETTINGS" "$ROOT/ai-settings.expected"
cp "$_AI_DATA/sentinel.txt" "$ROOT/ai-data.expected"
cp "$P3_SETTINGS" "$ROOT/def-settings.expected"
printf 'default-datastore\n' > "$P3_DATA_DIR/sentinel.txt"
cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/def-data.expected"
PSIPHON_READINESS_TIMEOUT_SEC=20 p3_run_install --update --version 0.4.3
assert_rc "multi-instance update exits 0" 0 "$WD_RC"
assert_contains "multi-instance update completes" "$(combined_output)" \
    "updated psiphon-keenetic 0.4.2 -> 0.4.3"
p3_assert_current_version "multi-instance update" 0.4.3
assert_service_running "multi-instance update default"
_ai_sup=$(p3_pid_from_file "$ROOT/tmp/psiphon/instances/ai/run/supervisor.pid")
if [ -n "$_ai_sup" ] && test_pid_alive "$_ai_sup"; then
    pass "multi-instance update keeps ai supervisor running"
else
    fail "multi-instance update keeps ai supervisor running"
fi
assert_files_equal "multi-instance update preserves ai settings" \
    "$ROOT/ai-settings.expected" "$_AI_SETTINGS"
assert_files_equal "multi-instance update preserves ai datastore" \
    "$ROOT/ai-data.expected" "$_AI_DATA/sentinel.txt"
assert_files_equal "multi-instance update preserves default settings" \
    "$ROOT/def-settings.expected" "$P3_SETTINGS"
assert_files_equal "multi-instance update preserves default datastore" \
    "$ROOT/def-data.expected" "$P3_DATA_DIR/sentinel.txt"
assert_path_gone "multi-instance transaction finalized" "$P3_LIB_DIR/.transaction"
p3_stop_service
kb_restore_path

# ---------------------------------------------------------------------------
# 7. Rollback to a genuinely broken old version fails and restores current
# ---------------------------------------------------------------------------
printf '\n--- rollback to non-working old version restores current ---\n'
_RB_PORT=$(find_free_port)
kb_fresh_root_and_releases 0.4.2 0.4.3
kb_enable_minimal_path
p3_run_install --version 0.4.2 --socks-port "$_RB_PORT" --no-watchdog
assert_rc "rollback baseline 0.4.2 exits 0" 0 "$WD_RC"
PSIPHON_READINESS_TIMEOUT_SEC=20 p3_run_install --update --version 0.4.3
assert_rc "rollback prep update to 0.4.3 exits 0" 0 "$WD_RC"
p3_assert_current_version "rollback prep current 0.4.3" 0.4.3
# Break only the candidate rollback target (0.4.2).
cat > "$P3_LIB_DIR/0.4.2/sbin/psiphon-tunnel-core" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod 755 "$P3_LIB_DIR/0.4.2/sbin/psiphon-tunnel-core"
PSIPHON_READINESS_TIMEOUT_SEC=20 p3_run_cli rollback
assert_rc "rollback to broken version fails" 1 "$WD_RC"
_comb=$(combined_output)
assert_contains "broken rollback reports failure" "$_comb" "rollback failed; restored 0.4.3"
assert_contains "broken rollback diagnostics identify failure stage" "$_comb" "readiness check failed"
p3_assert_current_version "broken rollback restores current 0.4.3" 0.4.3
assert_service_running "broken rollback restores working service"
p3_stop_service
kb_restore_path

# ---------------------------------------------------------------------------
# 8. Archive/helper integrity and compatibility failures before activation
# ---------------------------------------------------------------------------
for _mut in missing-probe corrupt-probe incompatible-probe missing-manifest-hash; do
    printf '\n--- helper integrity failure: %s ---\n' "$_mut"
    _MUT_PORT=$(find_free_port)
    p3_root_new
    p3_make_release 0.4.3 working
    p3_make_release 0.7.0 working
    p3_set_latest 0.7.0
    kb_mutate_release_archive 0.7.0 "$_mut"
    kb_enable_minimal_path
    p3_run_install --version 0.4.3 --socks-port "$_MUT_PORT" --no-watchdog
    assert_rc "$_mut baseline 0.4.3 exits 0" 0 "$WD_RC"
    _before_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _before_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    p3_run_install --update --version 0.7.0
    assert_ne "$_mut update fails" "0" "$WD_RC"
    _comb=$(combined_output)
    case "$_mut" in
        missing-probe)
            assert_contains "$_mut names missing helper file" "$_comb" "missing required file sbin/psiphon-probe"
            ;;
        corrupt-probe)
            assert_contains "$_mut detects helper checksum mismatch" "$_comb" "checksum mismatch for archive psiphon-probe"
            ;;
        incompatible-probe)
            assert_contains "$_mut detects incompatible helper" "$_comb" "incompatible (requires capability socks5-check-v1)"
            ;;
        missing-manifest-hash)
            assert_contains "$_mut detects missing manifest hash" "$_comb" "PSIPHON_PROBE_SHA256"
            ;;
    esac
    p3_assert_current_version "$_mut leaves current v0.4.3" 0.4.3
    assert_eq "$_mut leaves supervisor untouched" "$_before_sup" \
        "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
    assert_eq "$_mut leaves client untouched" "$_before_cli" \
        "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
    assert_path_gone "$_mut creates no transaction" "$P3_LIB_DIR/.transaction"
    assert_file_absent "$_mut leaves no 0.7.0 dir" "$P3_LIB_DIR/0.7.0"
    assert_files_equal "$_mut leaves settings untouched" "$ROOT/settings.expected" "$P3_SETTINGS"
    assert_service_running "$_mut baseline service still running"
    p3_stop_service
    kb_restore_path
done

p3_stop_service
finish_tests
