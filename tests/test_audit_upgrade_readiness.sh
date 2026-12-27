#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 11 audit findings:
# - A-08: psiphon update unsets PSIPHON_INSTANCE so named instances are restarted onto the new version
# - A-10: S99psiphon rc.unslung boot starts enabled named instances even when default AUTOSTART_ENABLED=0 or default fails
# - A-33: S99psiphon recovery restores ALL links (including check helpers + psiphon-ndm) and removes all links on fresh rollback
# - A-34: valid_version_dir refuses committed recovery when any required executable or template is missing
# - A-35: psiphon update recovers open .transaction BEFORE checking "already up to date"
# - A-36: install.sh verify_service requires psiphon-tunnel-core + verified loopback SOCKS LISTEN for default & named instances

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

# ---------------------------------------------------------------------------
# A-08: CLI psiphon update restarts both default AND named instances
# ---------------------------------------------------------------------------
printf '\n--- A-08: psiphon update restarts named instances (unsets PSIPHON_INSTANCE) ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_make_release 0.4.1 working
p3_set_latest 0.4.1
p3_run_install --version 0.4.0 --no-watchdog
assert_rc "A-08 prep: install 0.4.0 exits 0" 0 "$WD_RC"
p3_run_cli instance create ai --socks-port 10820 --region DE
assert_rc "A-08 prep: create instance ai exits 0" 0 "$WD_RC"
p3_run_cli -i ai start
assert_rc "A-08 prep: start ai exits 0" 0 "$WD_RC"

_a08_def_sup_before=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_a08_ai_sup_before=$(p3_pid_from_file "$ROOT/tmp/psiphon/instances/ai/run/supervisor.pid")
_a08_ai_cli_before=$(p3_pid_from_file "$ROOT/tmp/psiphon/instances/ai/run/client.pid")

# Run update via CLI (NOT install.sh directly) — reproduces A-08!
p3_run_cli update --version 0.4.1
assert_rc "A-08: psiphon update --version 0.4.1 exits 0" 0 "$WD_RC"

_a08_def_sup_after=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_a08_ai_sup_after=$(p3_pid_from_file "$ROOT/tmp/psiphon/instances/ai/run/supervisor.pid")
_a08_ai_cli_after=$(p3_pid_from_file "$ROOT/tmp/psiphon/instances/ai/run/client.pid")
assert_ne "A-08: default supervisor PID changed after CLI update" "$_a08_def_sup_before" "$_a08_def_sup_after"
assert_ne "A-08: ai supervisor PID changed after CLI update" "$_a08_ai_sup_before" "$_a08_ai_sup_after"
assert_ne "A-08: ai client PID changed after CLI update" "$_a08_ai_cli_before" "$_a08_ai_cli_after"
if test_pid_alive "$_a08_ai_sup_after" && test_pid_alive "$_a08_ai_cli_after"; then
    pass "A-08: ai supervisor and client are alive after CLI update"
else
    fail "A-08: ai supervisor/client not alive after CLI update"
fi

# Stop both cleanly for A-10 test
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" "$P3_INIT" stop >/dev/null 2>&1 || true

# ---------------------------------------------------------------------------
# A-10: rc.unslung boot with default AUTOSTART_ENABLED=0 still starts enabled named instance
# ---------------------------------------------------------------------------
printf '\n--- A-10: rc.unslung boot starts enabled named instance when default autostart=0 ---\n'
p3_run_cli config set AUTOSTART_ENABLED 0
assert_rc "A-10 prep: default AUTOSTART_ENABLED=0" 0 "$WD_RC"
p3_run_cli instance create disabled1 --socks-port 10821 --autostart 0
assert_rc "A-10 prep: create disabled1 with autostart=0" 0 "$WD_RC"

# Invoke S99psiphon via symlink named rc.unslung (without PSIPHON_MANUAL_START)
ln -sf "$P3_INIT" "$ROOT/rc.unslung"
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$ROOT/rc.unslung" start </dev/null >"$ROOT/a10.out" 2>"$ROOT/a10.err"
assert_rc "A-10: rc.unslung start exits 0" 0 "$?"

_a10_def=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid" || true)
_a10_ai=$(p3_pid_from_file "$ROOT/tmp/psiphon/instances/ai/run/supervisor.pid" || true)
_a10_dis=$(p3_pid_from_file "$ROOT/tmp/psiphon/instances/disabled1/run/supervisor.pid" || true)
assert_eq "A-10: default stayed stopped (AUTOSTART_ENABLED=0)" "" "$_a10_def"
assert_ne "A-10: ai started at boot despite default AUTOSTART_ENABLED=0" "" "$_a10_ai"
assert_eq "A-10: disabled1 stayed stopped (AUTOSTART_ENABLED=0)" "" "$_a10_dis"
if [ -n "$_a10_ai" ] && test_pid_alive "$_a10_ai"; then
    pass "A-10: ai supervisor is running"
else
    fail "A-10: ai supervisor not running"
fi

# Stop cleanly
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" "$P3_INIT" stop >/dev/null 2>&1 || true

# ---------------------------------------------------------------------------
# A-33: S99psiphon recovery restores ALL links and cleans ALL links on fresh rollback
# ---------------------------------------------------------------------------
printf '\n--- A-33: S99psiphon recovery restores helper links and cleans fresh links ---\n'
# Point optional helper links to stale 0.4.0 while current is 0.4.1 with open activating txn (from=0.4.0 to=0.4.1)
for _h in psiphon-check-youtube psiphon-check-gemini psiphon-check-custom psiphon-ndm; do
    ln -sf "$P3_LIB_DIR/0.4.1/sbin/$_h" "$P3_PREFIX/sbin/$_h"
done
cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=2
op=update
phase=activating
from=0.4.0
to=0.4.1
backup=
was_running=0
running_instances=
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=0
EOF
p3_run_cli config set AUTOSTART_ENABLED 1
PSIPHON_ROOT="$ROOT" PSIPHON_INSTANCE=default PSIPHON_MANUAL_START=1 \
    PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$P3_INIT" start </dev/null >"$ROOT/a33.out" 2>"$ROOT/a33.err"
assert_rc "A-33: S99 start recovers activating update to 0.4.0" 0 "$?"
for _h in psiphon-check-youtube psiphon-check-gemini psiphon-check-custom psiphon-ndm; do
    if [ -f "$P3_LIB_DIR/0.4.0/sbin/$_h" ]; then
        assert_eq "A-33: $_h symlink restored to 0.4.0" "$P3_LIB_DIR/0.4.0/sbin/$_h" \
            "$(readlink "$P3_PREFIX/sbin/$_h" 2>/dev/null || true)"
    fi
done
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" "$P3_INIT" stop >/dev/null 2>&1 || true

# Fresh-install recovery in S99 must remove bin/psiphon and all sbin/* symlinks too
_a33_root=$(mktemp -d "${TMPDIR:-/tmp}/a33fresh.XXXXXX")
mkdir -p "$_a33_root/opt/lib/psiphon/0.4.0/bin" "$_a33_root/opt/lib/psiphon/0.4.0/sbin" \
         "$_a33_root/opt/bin" "$_a33_root/opt/sbin" "$_a33_root/opt/etc/init.d" \
         "$_a33_root/opt/etc/psiphon" "$_a33_root/tmp"
cp "$REPO_DIR/etc/init.d/S99psiphon" "$_a33_root/S99.standalone"
chmod 755 "$_a33_root/S99.standalone"
ln -sf "$_a33_root/opt/lib/psiphon/0.4.0/bin/psiphon" "$_a33_root/opt/bin/psiphon"
for _sb in psiphon-run psiphon-supervisor psiphon-watchdog psiphon-watchdogd \
           psiphon-tunnel-core psiphon-check-youtube psiphon-check-gemini \
           psiphon-check-custom psiphon-ndm; do
    ln -sf "$_a33_root/opt/lib/psiphon/0.4.0/sbin/$_sb" "$_a33_root/opt/sbin/$_sb"
done
printf '0.4.0\n' > "$_a33_root/opt/lib/psiphon/current"
cat > "$_a33_root/opt/lib/psiphon/.transaction" <<'EOF'
version=2
op=install
phase=activating
from=
to=0.4.0
backup=
was_running=0
running_instances=
fresh=1
settings_existed=0
data_existed=0
settings_snapshot=0
EOF
PSIPHON_ROOT="$_a33_root" PSIPHON_INSTANCE=default PSIPHON_MANUAL_START=1 \
    "$TEST_SHELL_BIN" "$_a33_root/S99.standalone" start </dev/null >"$_a33_root/out" 2>"$_a33_root/err" || true
assert_file_absent "A-33 (fresh): bin/psiphon symlink removed" "$_a33_root/opt/bin/psiphon"
assert_file_absent "A-33 (fresh): sbin/psiphon-tunnel-core symlink removed" "$_a33_root/opt/sbin/psiphon-tunnel-core"
assert_file_absent "A-33 (fresh): sbin/psiphon-ndm symlink removed" "$_a33_root/opt/sbin/psiphon-ndm"
assert_file_absent "A-33 (fresh): .transaction removed" "$_a33_root/opt/lib/psiphon/.transaction"
rm -rf "$_a33_root"

# ---------------------------------------------------------------------------
# A-34: committed recovery refuses incomplete version dir (missing core/S99)
# ---------------------------------------------------------------------------
printf '\n--- A-34: committed recovery rejects incomplete version directory ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0 --no-watchdog
assert_rc "A-34 prep: install 0.4.0 exits 0" 0 "$WD_RC"
p3_stop_service

# Remove psiphon-tunnel-core from 0.4.0 and write a committed transaction targeting 0.4.0
rm -f "$P3_LIB_DIR/0.4.0/sbin/psiphon-tunnel-core"
cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=2
op=update
phase=committed
from=0.3.0
to=0.4.0
backup=
was_running=0
running_instances=
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=0
EOF
p3_run_cli start
assert_ne "A-34: CLI committed recovery fails when sbin/psiphon-tunnel-core is missing" "0" "$WD_RC"
assert_file_exists "A-34: .transaction preserved for manual recovery" "$P3_LIB_DIR/.transaction"

# ---------------------------------------------------------------------------
# A-35: psiphon update recovers open .transaction BEFORE already-up-to-date check
# ---------------------------------------------------------------------------
printf '\n--- A-35: psiphon update recovers open .transaction even when version matches ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0 --no-watchdog
assert_rc "A-35 prep: install 0.4.0 exits 0" 0 "$WD_RC"
p3_stop_service

# Leave current=0.4.0 with open committed transaction and a stale link
rm -f "$P3_PREFIX/sbin/psiphon-ndm"
cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=2
op=update
phase=committed
from=0.3.0
to=0.4.0
backup=
was_running=0
running_instances=
fresh=0
settings_existed=1
data_existed=1
settings_snapshot=0
EOF
# --check must stay read-only and warn about open transaction
p3_run_cli update --check --version 0.4.0
assert_rc "A-35: update --check exits 0" 0 "$WD_RC"
assert_file_exists "A-35: update --check did NOT remove .transaction" "$P3_LIB_DIR/.transaction"
assert_contains "A-35: update --check warned about unfinished transaction" \
    "$(cat "$ROOT/err")" "unfinished"

# Real update with same version 0.4.0 MUST recover .transaction before returning up-to-date!
p3_run_cli update --version 0.4.0
assert_rc "A-35: psiphon update --version 0.4.0 exits 0 after recovery" 0 "$WD_RC"
assert_file_absent "A-35: .transaction finalized and removed before already-up-to-date" "$P3_LIB_DIR/.transaction"
assert_eq "A-35: missing symlink psiphon-ndm restored during recovery" \
    "$P3_LIB_DIR/0.4.0/sbin/psiphon-ndm" "$(readlink "$P3_PREFIX/sbin/psiphon-ndm" 2>/dev/null || true)"

# ---------------------------------------------------------------------------
# A-36: verify_service rejects core process that does NOT bind loopback SOCKS port
# ---------------------------------------------------------------------------
printf '\n--- A-36: verify_service requires real loopback SOCKS LISTEN owned by core ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_make_release 0.4.1 working
p3_set_latest 0.4.1
p3_run_install --version 0.4.0 --no-watchdog
assert_rc "A-36 prep: working 0.4.0 install succeeds with real SOCKS listener" 0 "$WD_RC"
assert_eq "A-36 prep: current is 0.4.0" "0.4.0" "$(cat "$P3_CURRENT_FILE")"

# Update to 0.4.1 while fake-client-p3 does NOT bind/listen (PSIPHON_FAKE_NO_LISTEN=1) -> MUST ROLL BACK!
PSIPHON_FAKE_NO_LISTEN=1 p3_run_install --update --version 0.4.1
assert_ne "A-36: update fails when new core stays alive without binding SOCKS port" "0" "$WD_RC"
assert_eq "A-36: current rolled back to 0.4.0 after non-listening core" "0.4.0" "$(cat "$P3_CURRENT_FILE")"

# ---------------------------------------------------------------------------
# A-36 (targeted): SOCKS5 protocol readiness & foreign-listener rejection
# ---------------------------------------------------------------------------
printf '\n--- A-36 (targeted): real SOCKS5 greeting readiness & rollback ownership ---\n'
if command -v nc >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    _a36_port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
    a36_make_core_release() {
        _a36_ver=$1
        _a36_mode=$2
        p3_make_release "$_a36_ver" working
        _a36_ar="$P3_RELEASE_DIR/v${_a36_ver}/psiphon-keenetic-${_a36_ver}-aarch64.tar.gz"
        _a36_td=$(mktemp -d "${TMPDIR:-/tmp}/a36r.XXXXXX")
        tar -xzf "$_a36_ar" -C "$_a36_td"
        _a36_core="$_a36_td/psiphon-keenetic-${_a36_ver}-aarch64/sbin/psiphon-tunnel-core"
        cat > "$_a36_core" <<EOF
#!/bin/sh
_mode="$_a36_mode"
_port="$_a36_port"
_bound_ino=""
_srv_pid=""
if [ "\${1:-}" = "--a36-bound" ] && [ "\$#" -ge 3 ]; then
    _bound_ino=\$2
    _srv_pid=\$3
    shift 3
fi
if [ -z "\$_bound_ino" ]; then
    exec python3 -c '
import os, socket, sys, threading, time
script, mode, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
orig_args = sys.argv[4:]
tcp_file = os.environ.get("PSIPHON_NET_TCP_FILE", "")
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(8)
fd = s.fileno()
os.set_inheritable(fd, True)
ino = os.fstat(fd).st_ino or (os.getpid() * 1000 + 7)
ppid = os.getpid()
child = os.fork()
if child == 0:
    os.setsid()
    s.settimeout(0.5)
    while True:
        try:
            os.kill(ppid, 0)
        except OSError:
            break
        try:
            c, _ = s.accept()
        except socket.timeout:
            continue
        except Exception:
            break
        def handle(conn):
            try:
                if mode == "socks5":
                    d = conn.recv(3)
                    if d == b"\x05\x01\x00":
                        conn.sendall(b"\x05\x00")
                    time.sleep(2)
                elif mode == "http":
                    conn.recv(3)
                    conn.sendall(b"HTTP/1.1 400 Bad Request\r\n\r\n")
                else:
                    time.sleep(5)
            except Exception:
                pass
            finally:
                try: conn.close()
                except Exception: pass
        threading.Thread(target=handle, args=(c,), daemon=True).start()
    os._exit(0)
if tcp_file and tcp_file != "/proc/net/tcp":
    if not os.path.exists(tcp_file):
        with open(tcp_file, "w") as f:
            f.write("  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n")
    with open(tcp_file, "a") as f:
        f.write(f"  99: 0100007F:{port:04X} 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 {ino}\n")
os.execv("/bin/sh", ["/bin/sh", script, "--a36-bound", str(ino), str(child)] + orig_args)
' "\$0" "\$_mode" "\$_port" "\$@"
fi
_sleep_pid=""
cleanup_srv() {
    [ -n "\$_sleep_pid" ] && kill "\$_sleep_pid" 2>/dev/null || true
    [ -n "\$_srv_pid" ] && kill -KILL "\$_srv_pid" 2>/dev/null || true
    if [ -n "\$_bound_ino" ] && [ -n "\${PSIPHON_NET_TCP_FILE:-}" ] && [ "\$PSIPHON_NET_TCP_FILE" != "/proc/net/tcp" ] && [ -f "\$PSIPHON_NET_TCP_FILE" ]; then
        awk -v ino="\$_bound_ino" '\$10 != ino { print }' "\$PSIPHON_NET_TCP_FILE" > "\$PSIPHON_NET_TCP_FILE.tmp.\$\$" 2>/dev/null && mv -f "\$PSIPHON_NET_TCP_FILE.tmp.\$\$" "\$PSIPHON_NET_TCP_FILE" 2>/dev/null || true
    fi
    exit 0
}
trap 'cleanup_srv' TERM INT
while :; do
    sleep 10 &
    _sleep_pid=\$!
    wait "\$_sleep_pid" 2>/dev/null || true
done
EOF
        chmod 755 "$_a36_core"
        COPYFILE_DISABLE=1 tar -czf "$_a36_ar" -C "$_a36_td" "psiphon-keenetic-${_a36_ver}-aarch64"
        rm -rf "$_a36_td"
        _a36_h=$(p3_sha256_file "$_a36_ar")
        awk -v h="$_a36_h" -v n="psiphon-keenetic-${_a36_ver}-aarch64.tar.gz" '
            $2 == n { print h "  " n; next } { print }
        ' "$P3_RELEASE_DIR/v${_a36_ver}/SHA256SUMS" > "$P3_RELEASE_DIR/v${_a36_ver}/SHA256SUMS.tmp"
        mv -f "$P3_RELEASE_DIR/v${_a36_ver}/SHA256SUMS.tmp" "$P3_RELEASE_DIR/v${_a36_ver}/SHA256SUMS"
    }

    p3_root_new
    a36_make_core_release 0.4.0 socks5
    a36_make_core_release 0.4.1 http
    a36_make_core_release 0.4.2 hang
    a36_make_core_release 0.4.3 socks5
    p3_set_latest 0.4.3

    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 p3_run_install --version 0.4.0 --socks-port "$_a36_port" --no-watchdog
    assert_rc "A-36 (targeted): real SOCKS5 core 0.4.0 installs cleanly" 0 "$WD_RC"
    assert_eq "A-36 (targeted): current is 0.4.0" "0.4.0" "$(cat "$P3_CURRENT_FILE")"

    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 p3_run_install --update --version 0.4.1
    assert_ne "A-36 (targeted): update rejects non-SOCKS5 HTTP listener on SOCKS port" "0" "$WD_RC"
    assert_eq "A-36 (targeted): rolled back to 0.4.0 after non-SOCKS5 listener" "0.4.0" "$(cat "$P3_CURRENT_FILE")"

    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 p3_run_install --update --version 0.4.2
    assert_ne "A-36 (targeted): update rejects hung TCP listener on SOCKS port" "0" "$WD_RC"
    assert_eq "A-36 (targeted): rolled back to 0.4.0 after hung listener" "0.4.0" "$(cat "$P3_CURRENT_FILE")"

    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 p3_run_install --update --version 0.4.3
    assert_rc "A-36 (targeted): update succeeds with real SOCKS5 responder 0.4.3" 0 "$WD_RC"
    assert_eq "A-36 (targeted): current advanced to 0.4.3" "0.4.3" "$(cat "$P3_CURRENT_FILE")"
    p3_stop_service
elif command -v nc >/dev/null 2>&1 && nc --help 2>&1 | grep -q BusyBox; then
    # Direct BusyBox nc SOCKS5 greeting unit verification when python3 is unavailable
    _a36_fn="$(mktemp "${TMPDIR:-/tmp}/a36fn.XXXXXX")"
    awk '/^socks5_greeting_ok\(\)/,/^}/ { print }' "$REPO_DIR/install.sh" > "$_a36_fn"
    (printf '\005\000'; sleep 1) | nc -l -p 18942 >/dev/null 2>&1 &
    _ncp=$!
    sleep 1
    # shellcheck disable=SC2016  # $1 expands inside subshell
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 "$TEST_SHELL_BIN" -c '. "$1"; socks5_greeting_ok default 18942' sh "$_a36_fn"
    assert_rc "A-36 (BusyBox nc): socks5_greeting_ok accepts 0500 reply" 0 "$?"
    kill -KILL "$_ncp" 2>/dev/null || true; wait "$_ncp" 2>/dev/null || true

    (printf 'HTTP/1.1 400\r\n'; sleep 1) | nc -l -p 18943 >/dev/null 2>&1 &
    _ncp=$!
    sleep 1
    # shellcheck disable=SC2016  # $1 expands inside subshell
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 "$TEST_SHELL_BIN" -c '. "$1"; socks5_greeting_ok default 18943' sh "$_a36_fn"
    assert_ne "A-36 (BusyBox nc): socks5_greeting_ok rejects HTTP reply" "0" "$?"
    kill -KILL "$_ncp" 2>/dev/null || true; wait "$_ncp" 2>/dev/null || true

    sleep 5 | nc -l -p 18944 >/dev/null 2>&1 &
    _ncp=$!
    sleep 1
    # shellcheck disable=SC2016  # $1 expands inside subshell
    PSIPHON_VERIFY_SOCKS5_HANDSHAKE=1 "$TEST_SHELL_BIN" -c '. "$1"; socks5_greeting_ok default 18944' sh "$_a36_fn"
    assert_ne "A-36 (BusyBox nc): socks5_greeting_ok rejects hung TCP listener" "0" "$?"
    kill -KILL "$_ncp" 2>/dev/null || true; wait "$_ncp" 2>/dev/null || true
    rm -f "$_a36_fn"
fi

# Rollback viability check (bin/psiphon cli_service_viable) rejects foreign loopback listener on Linux
if [ -d /proc/self/fd ]; then
    p3_root_new
    p3_make_release 0.4.0 working
    p3_run_install --version 0.4.0 --no-watchdog
    assert_rc "A-36 (rollback) prep: install 0.4.0 exits 0" 0 "$WD_RC"
    # Replace net_tcp with ONLY a foreign loopback inode (999888777) NOT owned by client.pid!
    printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n' > "$PSIPHON_NET_TCP_FILE"
    printf '  99: 0100007F:2A3A 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 999888777\n' >> "$PSIPHON_NET_TCP_FILE"
    _a36_bfn="$(mktemp "${TMPDIR:-/tmp}/a36bfn.XXXXXX")"
    awk '/^case "\$\{1:-status\}" in/ { exit } { print }' "$P3_PREFIX/bin/psiphon" > "$_a36_bfn"
    # shellcheck disable=SC2016  # $1 expands inside subshell
    PSIPHON_ROOT="$ROOT" PSIPHON_NET_TCP_FILE="$PSIPHON_NET_TCP_FILE" PSIPHON_NET_TCP6_FILE="$PSIPHON_NET_TCP6_FILE" \
        "$TEST_SHELL_BIN" -c '. "$1"; cli_apply_instance_paths default; cli_service_viable' sh "$_a36_bfn"
    assert_ne "A-36 (rollback): cli_service_viable rejects foreign-owned loopback listener" "0" "$?"
    rm -f "$_a36_bfn"
    p3_stop_service
fi

p3_stop_service
finish_tests
