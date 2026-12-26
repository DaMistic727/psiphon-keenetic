#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2012  # ls -ld for portable mode checks
# Coverage (v0.1.3 P1.5/P2): curl timeouts/retries without TLS disable, unique
# 0700 temp dirs, /tmp free-space check, tar path traversal/symlink rejection,
# interrupted download cleanup, installer/CLI operation lock contention,
# update --check, and extended doctor checks (RAM, tmpfs, config, transaction,
# orphan processes).
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

make_malicious_archive() {
    _mma_kind=$1
    _mma_name="psiphon-keenetic-0.1.0-aarch64"
    _mma_out="$P3_RELEASE_DIR/v0.1.0/${_mma_name}.tar.gz"
    python3 - "$_mma_out" "$_mma_kind" "$_mma_name" <<'PY'
import io
import sys
import tarfile

out, kind, root = sys.argv[1], sys.argv[2], sys.argv[3]

def add_file(tar, name, data=b"x"):
    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mode = 0o644
    tar.addfile(info, io.BytesIO(data))

with tarfile.open(out, "w:gz") as tar:
    add_file(tar, root + "/VERSION", b"0.1.0\n")
    if kind == "traversal":
        add_file(tar, root + "/../escaped.txt", b"escaped\n")
    elif kind == "absolute":
        add_file(tar, "/tmp/psiphon-evil-absolute.txt", b"escaped\n")
    elif kind == "symlink":
        info = tarfile.TarInfo(root + "/evil-link")
        info.type = tarfile.SYMTYPE
        info.linkname = "/tmp/psiphon-evil-link"
        tar.addfile(info)
PY
    _mma_hash=$(p3_sha256_file "$_mma_out")
    awk -v n="${_mma_name}.tar.gz" -v h="$_mma_hash" '
        BEGIN { done = 0 }
        $2 == n { print h "  " n; done = 1; next }
        { print }
        END { if (!done) print h "  " n }
    ' "$P3_RELEASE_DIR/v0.1.0/SHA256SUMS" > "$P3_RELEASE_DIR/v0.1.0/SHA256SUMS.tmp"
    mv -f "$P3_RELEASE_DIR/v0.1.0/SHA256SUMS.tmp" "$P3_RELEASE_DIR/v0.1.0/SHA256SUMS"
}

run_install_bg() {
    PSIPHON_ROOT="$ROOT" PSIPHON_REPO="$PSIPHON_REPO" \
        PSIPHON_RELEASE_BASE_URL="$PSIPHON_RELEASE_BASE_URL" \
        PSIPHON_NET_TCP_FILE="$PSIPHON_NET_TCP_FILE" \
        PSIPHON_NET_TCP6_FILE="$PSIPHON_NET_TCP6_FILE" \
        PSIPHON_NONINTERACTIVE=1 P3_MOCK_CONF="$P3_MOCK_CONF" \
        MOCK_RELEASE_DIR="$P3_RELEASE_DIR" \
        PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" "$@" \
        < /dev/null > "$ROOT/out" 2> "$ROOT/err" &
    BG_INSTALL_PID=$!
    track_pid "$BG_INSTALL_PID"
}

printf '\n--- curl timeout/retry flags and TLS verification remain enabled ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
p3_run_install --version 0.1.0
assert_rc "flag inspection install exits 0" 0 "$WD_RC"
assert_file_contains "install curl disables ~/.curlrc and enforces https redirects" "$P3_MOCKCONF/curl.log" \
    "args=-q -fsSL --proto =https --proto-redir =https"
assert_file_contains "install curl uses connect-timeout" "$P3_MOCKCONF/curl.log" \
    "--connect-timeout 15 --max-time 300"
assert_file_contains "install curl uses bounded retry" "$P3_MOCKCONF/curl.log" \
    "--retry 3 --retry-delay 2 --retry-connrefused"
assert_file_not_contains "install curl does not disable TLS verification" \
    "$P3_MOCKCONF/curl.log" "--insecure"
assert_file_not_contains "install curl has no -k flag" "$P3_MOCKCONF/curl.log" \
    "args=-k"

printf '\n--- free space check covers both /opt and /tmp ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
p3_conf_set df_avail 1048576
p3_conf_set df_avail_tmp 1024
p3_clear_mock_logs
p3_run_install --version 0.1.0
assert_rc "low /tmp free space exits 1" 1 "$WD_RC"
assert_contains "low /tmp free space reports tmp path" "$(combined_output)" \
    "$ROOT/tmp"
assert_file_contains "df queried /opt" "$P3_MOCKCONF/df.log" "$P3_PREFIX"
assert_file_contains "df queried /tmp" "$P3_MOCKCONF/df.log" "$ROOT/tmp"
assert_path_gone "low /tmp space leaves no current pointer" "$P3_CURRENT_FILE"
assert_eq "low /tmp space makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
p3_conf_unset df_avail_tmp

printf '\n--- unsafe archive paths and symlinks are rejected ---\n'
for _kind in traversal absolute symlink; do
    p3_root_new
    p3_make_release 0.1.0 working
    p3_set_latest 0.1.0
    make_malicious_archive "$_kind"
    p3_clear_mock_logs
    p3_run_install --version 0.1.0
    assert_rc "malicious archive ($_kind) exits 1" 1 "$WD_RC"
    if printf '%s\n' "$(combined_output)" | grep -E -i -q 'unsafe archive|unsafe path|unexpected path|archive layout'; then
        pass "malicious archive ($_kind) reports unsafe archive error"
    else
        fail "malicious archive ($_kind) reports unsafe archive error ($(combined_output | tr '\n' ' '))"
    fi
    assert_path_gone "malicious archive ($_kind) did not create current" "$P3_CURRENT_FILE"
    assert_path_gone "malicious archive ($_kind) did not extract version dir" "$P3_LIB_DIR/0.1.0"
    assert_path_gone "malicious archive ($_kind) did not escape to /tmp file" \
        "/tmp/psiphon-evil-absolute.txt"
    assert_path_gone "malicious archive ($_kind) did not create escape link" \
        "/tmp/psiphon-evil-link"
    p3_assert_no_temp_leftovers "malicious archive ($_kind)"
done

printf '\n--- interrupted download cleans temp dirs and releases lock ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
p3_conf_set curl_delay_match "psiphon-keenetic-0.1.0-aarch64.tar.gz"
p3_conf_set curl_delay_sec 3
p3_clear_mock_logs
rm -f "$P3_MOCKCONF/curl_delay.marker"
run_install_bg --version 0.1.0
_bg_pid=$BG_INSTALL_PID
if wait_for_file "$P3_MOCKCONF/curl_delay.marker" 150; then
    pass "interrupted download reached delayed curl"
else
    fail "interrupted download reached delayed curl"
fi
_tmp_dir=$(ls -d "$ROOT"/tmp/psiphon-install.* 2>/dev/null | head -n 1)
assert_file_mode "installer temp dir is 0700" "$_tmp_dir" "drwx------"
if [ -L "$ROOT/tmp/psiphon.ops.lock" ]; then
    pass "installer lock symlink exists while operation runs"
else
    fail "installer lock symlink exists while operation runs"
fi
kill -TERM "$_bg_pid" 2>/dev/null || true
wait "$_bg_pid" 2>/dev/null
WD_RC=$?
assert_ne "interrupted install exits nonzero" "0" "$WD_RC"
wait_pid_gone "$_bg_pid" 80 || true
assert_path_gone "interrupted install releases operation lock" \
    "$ROOT/tmp/psiphon.ops.lock"
assert_path_gone "interrupted install leaves no temp dir" "$_tmp_dir"
assert_path_gone "interrupted install installs no version" "$P3_LIB_DIR/0.1.0"
assert_path_gone "interrupted install leaves no settings" "$P3_SETTINGS"
p3_assert_no_temp_leftovers "interrupted download"
rm -f "$P3_MOCKCONF/curl_delay.marker"

printf '\n--- concurrent install while lock held fails clearly ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
p3_conf_set curl_delay_match "psiphon-keenetic-0.1.0-aarch64.tar.gz"
p3_conf_set curl_delay_sec 2
p3_clear_mock_logs
rm -f "$P3_MOCKCONF/curl_delay.marker"
run_install_bg --version 0.1.0
_bg_pid=$BG_INSTALL_PID
if wait_for_file "$P3_MOCKCONF/curl_delay.marker" 150; then
    pass "concurrent install first process entered delayed download"
else
    fail "concurrent install first process entered delayed download"
fi
p3_run_install --version 0.1.0
assert_rc "second concurrent install exits 1" 1 "$WD_RC"
assert_contains "second concurrent install reports busy lock" "$(combined_output)" \
    "another operation is already running"
wait "$_bg_pid" 2>/dev/null
_bg_rc=$?
assert_rc "first concurrent install completes successfully" 0 "$_bg_rc"
p3_assert_current_version "concurrent first install" 0.1.0
assert_service_running "concurrent first install service"
assert_file_absent "lock released after successful install" "$ROOT/tmp/psiphon.ops.lock"
p3_conf_unset curl_delay_match
p3_conf_unset curl_delay_sec
rm -f "$P3_MOCKCONF/curl_delay.marker"

printf '\n--- psiphon update --check reports availability without downloading installer ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
p3_run_install --version 0.1.0
assert_rc "update-check baseline install exits 0" 0 "$WD_RC"
_before_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_before_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
p3_clear_mock_logs
p3_run_cli update --check
assert_rc "update --check exits 0" 0 "$WD_RC"
assert_contains "update --check reports available version" "$(combined_output)" \
    "update available: 0.1.0 -> 0.2.0"
assert_file_contains "update --check fetches latest VERSION" "$P3_MOCKCONF/curl.log" \
    "/latest/download/VERSION"
assert_eq "update --check downloads no install.sh" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "/download/v0.2.0/install.sh")"
assert_eq "update --check downloads no archive" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "psiphon-keenetic-0.2.0")"
assert_file_contains "update --check uses curl timeouts" "$P3_MOCKCONF/curl.log" \
    "--connect-timeout 15"
p3_assert_current_version "update --check leaves current" 0.1.0
assert_eq "update --check leaves supervisor runtime" "$_before_sup" \
    "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
assert_eq "update --check leaves client runtime" "$_before_cli" \
    "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
p3_run_cli update --check --version 0.3.0
assert_rc "update --check --version exits 0" 0 "$WD_RC"
assert_contains "update --check --version reports available" "$(combined_output)" \
    "update available: 0.1.0 -> 0.3.0"
p3_run_cli update --check --force
assert_rc "update --check --force rejected rc2" 2 "$WD_RC"
p3_run_install --update --version 0.2.0
assert_rc "update to 0.2.0 for check exits 0" 0 "$WD_RC"
p3_clear_mock_logs
p3_run_cli update --check
assert_rc "up-to-date check exits 0" 0 "$WD_RC"
assert_contains "up-to-date check reports current" "$(combined_output)" \
    "already up to date (0.2.0)"
assert_eq "up-to-date check downloads no installer" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "install.sh")"

printf '\n--- interrupted CLI update (exec installer) forwards TERM and releases lock/tmpdir ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
p3_run_install --version 0.1.0
assert_rc "CLI interrupt baseline install exits 0" 0 "$WD_RC"
_cli_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_cli_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
p3_conf_set curl_delay_match "psiphon-keenetic-0.2.0-aarch64.tar.gz"
p3_conf_set curl_delay_sec 3
rm -f "$P3_MOCKCONF/curl_delay.marker"
p3_clear_mock_logs
PSIPHON_ROOT="$ROOT" PSIPHON_REPO="$PSIPHON_REPO" \
    PSIPHON_RELEASE_BASE_URL="$PSIPHON_RELEASE_BASE_URL" \
    PSIPHON_NET_TCP_FILE="$PSIPHON_NET_TCP_FILE" \
    PSIPHON_NET_TCP6_FILE="$PSIPHON_NET_TCP6_FILE" \
    PSIPHON_NONINTERACTIVE=1 P3_MOCK_CONF="$P3_MOCK_CONF" \
    MOCK_RELEASE_DIR="$P3_RELEASE_DIR" \
    PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" update --version 0.2.0 \
    < /dev/null > "$ROOT/out" 2> "$ROOT/err" &
_upd_bg=$!
track_pid "$_upd_bg"
if wait_for_file "$P3_MOCKCONF/curl_delay.marker" 150; then
    pass "CLI update progressed to installer archive download"
else
    fail "CLI update progressed to installer archive download"
fi
if [ -L "$ROOT/tmp/psiphon.ops.lock" ]; then
    pass "exec'd installer/adopted lock present during update"
else
    fail "exec'd installer/adopted lock present during update"
fi
kill -TERM "$_upd_bg" 2>/dev/null || true
wait "$_upd_bg" 2>/dev/null
_upd_rc=$?
assert_ne "interrupted CLI update exits nonzero" "0" "$_upd_rc"
assert_path_gone "interrupted CLI update releases lock" "$ROOT/tmp/psiphon.ops.lock"
_upd_left="$(ls -d "$ROOT"/tmp/psiphon-update.* 2>/dev/null | tr '\n' ' ')"
assert_eq "interrupted CLI update leaves no update temp dir" "" "$_upd_left"
p3_assert_no_temp_leftovers "interrupted CLI update"
p3_assert_current_version "interrupted CLI update keeps old version" 0.1.0
assert_eq "interrupted CLI update did not stop old supervisor" "$_cli_old_sup" \
    "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
assert_eq "interrupted CLI update did not stop old client" "$_cli_old_cli" \
    "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
assert_service_running "after interrupted CLI update"
p3_conf_unset curl_delay_match
p3_conf_unset curl_delay_sec
rm -f "$P3_MOCKCONF/curl_delay.marker"

printf '\n--- doctor extended checks: RAM, tmpfs, config, transaction, orphans ---\n'
p3_reset_installed_root
p3_stop_service
p3_net_files_init
cp "$P3_SETTINGS" "$ROOT/settings.doctor.bak"
printf 'MemTotal: 65536 kB\nMemAvailable: 4096 kB\n' > "$ROOT/meminfo.low"
printf 'MemTotal: 65536 kB\nMemAvailable: 32768 kB\n' > "$ROOT/meminfo.ok"
export PSIPHON_MEMINFO_FILE="$ROOT/meminfo.low"
p3_clear_mock_logs
p3_run_cli doctor
assert_rc "doctor low RAM exits 1" 1 "$WD_RC"
assert_file_contains "doctor low RAM reports memory FAIL" "$ROOT/out" "FAIL memory:"
export PSIPHON_MEMINFO_FILE="$ROOT/meminfo.ok"
p3_run_cli doctor
assert_rc "doctor sufficient RAM exits 0" 0 "$WD_RC"
assert_file_contains "doctor sufficient RAM reports OK" "$ROOT/out" "OK  memory: 32768 KB"
unset PSIPHON_MEMINFO_FILE

printf 'SOCKS_PORT=abc\nCHECK_INTERVAL_SEC=nope\n' >> "$P3_SETTINGS"
p3_run_cli doctor
assert_rc "doctor invalid config exits 1" 1 "$WD_RC"
assert_file_contains "doctor invalid config reports FAIL" "$ROOT/out" "FAIL config: invalid settings"
cp "$ROOT/settings.doctor.bak" "$P3_SETTINGS"

cat > "$P3_LIB_DIR/.transaction" <<'EOF'
version=1
op=update
phase=activating
from=0.1.0
to=0.2.0
backup=
was_running=1
fresh=0
EOF
p3_run_cli doctor
assert_rc "doctor pending transaction exits 1" 1 "$WD_RC"
assert_file_contains "doctor pending transaction reports FAIL" "$ROOT/out" \
    "FAIL transaction: unfinished update transaction"
rm -f "$P3_LIB_DIR/.transaction"

p3_conf_set df_avail 1048576
p3_conf_set df_avail_tmp 1024
p3_run_cli doctor
assert_rc "doctor low tmpfs exits 1" 1 "$WD_RC"
assert_file_contains "doctor low tmpfs reports FAIL" "$ROOT/out" "FAIL tmpfs:"
p3_conf_unset df_avail_tmp
p3_conf_set df_avail 1048576

"$P3_PREFIX/sbin/psiphon-tunnel-core" -config orphan-doctor </dev/null >/dev/null 2>&1 &
_doc_orphan=$!
track_pid "$_doc_orphan"
p3_run_cli doctor
assert_rc "doctor orphan process exits 1" 1 "$WD_RC"
assert_file_contains "doctor orphan process reports FAIL" "$ROOT/out" \
    "FAIL processes: project process running while service is stopped"
kill -TERM "$_doc_orphan" 2>/dev/null || true
wait_pid_gone "$_doc_orphan" 50 || true
p3_run_cli doctor
assert_rc "doctor clean after orphan removal exits 0" 0 "$WD_RC"

finish_tests
