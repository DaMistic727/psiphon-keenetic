#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2012  # ls -A portable directory listing for assertions
# Coverage (v0.1.2): standalone uninstall.sh and CLI `remove` alias remove
# every trace without needing the installed CLI: service, stable links,
# versioned lib, config, datastore, runtime, leftover installer/updater temp
# dirs and untracked orphan processes. Also covers --keep-config, idempotent
# second run, no-tty refusal, interactive /dev/tty confirmation via curl|sh,
# and workflow/release packaging of uninstall.sh.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

run_standalone() {
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        "$TEST_SHELL_BIN" "$REPO_DIR/uninstall.sh" "$@" \
        < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

run_standalone_no_tty() {
    if ! ( : < /dev/tty ) 2>/dev/null; then
        PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
            "$TEST_SHELL_BIN" "$REPO_DIR/uninstall.sh" \
            < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    elif [ -n "$P3_PERL" ]; then
        PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
            "$P3_PERL" -MPOSIX -e 'POSIX::setsid(); exec @ARGV or exit 127;' -- \
            "$TEST_SHELL_BIN" "$REPO_DIR/uninstall.sh" \
            < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    elif [ -n "$P3_SETSID" ]; then
        PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
            "$P3_SETSID" "$TEST_SHELL_BIN" "$REPO_DIR/uninstall.sh" \
            < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    else
        PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
            "$TEST_SHELL_BIN" "$REPO_DIR/uninstall.sh" \
            < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    fi
    WD_RC=$?
    return 0
}

assert_paths_absent() {
    _apa_desc=$1
    assert_path_gone "$_apa_desc: bin/psiphon link" "$P3_PREFIX/bin/psiphon"
    assert_path_gone "$_apa_desc: psiphon-run link" "$P3_PREFIX/sbin/psiphon-run"
    assert_path_gone "$_apa_desc: psiphon-supervisor link" "$P3_PREFIX/sbin/psiphon-supervisor"
    assert_path_gone "$_apa_desc: psiphon-watchdog link" "$P3_PREFIX/sbin/psiphon-watchdog"
    assert_path_gone "$_apa_desc: psiphon-watchdogd link" "$P3_PREFIX/sbin/psiphon-watchdogd"
    assert_path_gone "$_apa_desc: psiphon-tunnel-core link" "$P3_PREFIX/sbin/psiphon-tunnel-core"
    assert_path_gone "$_apa_desc: init link" "$P3_INIT"
    assert_path_gone "$_apa_desc: template link" "$P3_TEMPLATE"
    assert_path_gone "$_apa_desc: generated config" "$P3_CONFIG"
    assert_path_gone "$_apa_desc: lib dir" "$P3_LIB_DIR"
    assert_path_gone "$_apa_desc: runtime dir" "$ROOT/tmp/psiphon"
}

assert_no_psiphon_traces() {
    _anpt_desc=$1
    _anpt_hits=""
    if [ -d "$P3_PREFIX" ]; then
        _anpt_hits=$(find "$P3_PREFIX" -iname '*psiphon*' -print 2>/dev/null | sort | tr '\n' ' ')
    fi
    assert_eq "$_anpt_desc: no psiphon-named paths under /opt" "" "$_anpt_hits"
    _anpt_tmp=""
    if [ -d "$ROOT/tmp" ]; then
        _anpt_tmp=$(find "$ROOT/tmp" -iname '*psiphon*' -print 2>/dev/null | sort | tr '\n' ' ')
    fi
    assert_eq "$_anpt_desc: no psiphon-named paths under /tmp" "" "$_anpt_tmp"
    _anpt_links=""
    if [ -d "$P3_PREFIX" ]; then
        _anpt_links=$(find "$P3_PREFIX" -type l -print 2>/dev/null | sort | tr '\n' ' ')
    fi
    assert_eq "$_anpt_desc: no leftover symlinks under /opt" "" "$_anpt_links"
}

assert_pid_gone() {
    _apg_desc=$1
    _apg_pid=$2
    if [ -z "$_apg_pid" ]; then
        pass "$_apg_desc (no PID recorded)"
        return 0
    fi
    if wait_pid_gone "$_apg_pid" 80; then
        pass "$_apg_desc"
    else
        fail "$_apg_desc (PID $_apg_pid still alive)"
    fi
}

prepare_full_root() {
    p3_root_new
    p3_make_release 0.1.2 working
    p3_set_latest 0.1.2
    p3_clear_mock_logs
    p3_run_install --version 0.1.2
    if [ "$WD_RC" -ne 0 ]; then
        echo "prepare_full_root: install failed rc=$WD_RC" >&2
        exit 1
    fi
    kv_set "$P3_SETTINGS" EGRESS_REGION '"DE"'
    printf '# complete-uninstall sentinel\n' >> "$P3_SETTINGS"
    chmod 600 "$P3_SETTINGS"
    cp "$P3_SETTINGS" "$ROOT/settings.expected"
    printf 'datastore-sentinel-v012\n' > "$P3_DATA_DIR/sentinel.txt"
    cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"
    # Traces a normal installer/update may leave behind plus an orphan process
    # that is NOT listed in any PID file.
    mkdir -p "$ROOT/tmp/psiphon-install.999" "$ROOT/tmp/psiphon-update.999"
    : > "$ROOT/tmp/psiphon-install.999/leftover"
    : > "$ROOT/tmp/psiphon-update.999/leftover"
    : > "$P3_PREFIX/etc/psiphon/.psiphon.config.999"
    "$P3_PREFIX/sbin/psiphon-tunnel-core" -config orphan </dev/null >/dev/null 2>&1 &
    ORPHAN_PID=$!
    track_pid "$ORPHAN_PID"
}

assert_service_before() {
    _asb_desc=$1
    OLD_SUP=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    OLD_CLI=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    OLD_WD=$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")
    assert_service_running "$_asb_desc service"
    if test_pid_alive "$ORPHAN_PID"; then
        pass "$_asb_desc: untracked orphan process alive before uninstall"
    else
        fail "$_asb_desc: untracked orphan process alive before uninstall"
    fi
    assert_file_exists "$_asb_desc: installer temp leftover exists" \
        "$ROOT/tmp/psiphon-install.999/leftover"
    assert_file_exists "$_asb_desc: updater temp leftover exists" \
        "$ROOT/tmp/psiphon-update.999/leftover"
}

# ---------------------------------------------------------------------------
# 1. No tty without --yes refuses unchanged; unknown arg rc 2; --help
# ---------------------------------------------------------------------------
printf '\n--- uninstall.sh: no tty without --yes refuses unchanged ---\n'
prepare_full_root
assert_service_before "standalone refusal"
run_standalone_no_tty
assert_rc "uninstall.sh without --yes and no tty exits 1" 1 "$WD_RC"
assert_file_contains "uninstall.sh no-tty refusal mentions tty/--yes" "$ROOT/err" "confirmation needs /dev/tty"
p3_assert_current_version "after standalone refusal" 0.1.2
p3_assert_active_layout "after standalone refusal" 0.1.2
p3_assert_installed_links "after standalone refusal" 0.1.2
assert_files_equal "refusal preserved settings" "$ROOT/settings.expected" "$P3_SETTINGS"
assert_files_equal "refusal preserved datastore" "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
assert_service_running "after standalone refusal service"
if test_pid_alive "$ORPHAN_PID"; then pass "refusal left orphan alive"; else fail "refusal left orphan alive"; fi
run_standalone --yes --bogus
assert_rc "uninstall.sh unknown arg exits 2" 2 "$WD_RC"
assert_file_contains "uninstall.sh usage mentions --yes" "$ROOT/err" "--yes"
run_standalone --help
assert_rc "uninstall.sh --help exits 0" 0 "$WD_RC"
assert_file_contains "uninstall.sh --help explains total removal" "$ROOT/out" "every file, setting, datastore, log, PID and process"
assert_service_running "after standalone help service"

# ---------------------------------------------------------------------------
# 2. uninstall.sh --yes removes everything, including orphans/temp leftovers
# ---------------------------------------------------------------------------
printf '\n--- uninstall.sh --yes full removal including orphan and leftovers ---\n'
_old_sup=$OLD_SUP
_old_cli=$OLD_CLI
_old_wd=$OLD_WD
_old_orphan=$ORPHAN_PID
run_standalone --yes
assert_rc "uninstall.sh --yes exits 0" 0 "$WD_RC"
assert_file_contains "uninstall.sh reports complete removal" "$ROOT/out" \
    "uninstalled completely: no files, configs, logs or processes remain"
assert_pid_gone "uninstall.sh stopped supervisor" "$_old_sup"
assert_pid_gone "uninstall.sh stopped client" "$_old_cli"
assert_pid_gone "uninstall.sh stopped watchdogd" "$_old_wd"
assert_pid_gone "uninstall.sh killed untracked orphan" "$_old_orphan"
assert_paths_absent "uninstall.sh full"
assert_path_gone "uninstall.sh removed settings.conf" "$P3_SETTINGS"
assert_path_gone "uninstall.sh removed etc/psiphon dir" "$P3_PREFIX/etc/psiphon"
assert_path_gone "uninstall.sh removed var/lib/psiphon dir" "$P3_PREFIX/var/lib/psiphon"
assert_path_gone "uninstall.sh removed install temp leftover dir" "$ROOT/tmp/psiphon-install.999"
assert_path_gone "uninstall.sh removed update temp leftover dir" "$ROOT/tmp/psiphon-update.999"
assert_path_gone "uninstall.sh removed hidden config temp" "$P3_PREFIX/etc/psiphon/.psiphon.config.999"
assert_no_psiphon_traces "uninstall.sh full"
assert_no_symlinks_under_prefix "uninstall.sh full"

printf '\n--- uninstall.sh second run is idempotent ---\n'
run_standalone --yes
assert_rc "second uninstall.sh --yes exits 0" 0 "$WD_RC"
assert_file_contains "second uninstall.sh reports complete removal" "$ROOT/out" \
    "uninstalled completely: no files, configs, logs or processes remain"
assert_no_psiphon_traces "second uninstall.sh"

# ---------------------------------------------------------------------------
# 3. Interactive curl|sh confirmation through /dev/tty (no / -- yes)
# ---------------------------------------------------------------------------
if command -v python3 >/dev/null 2>&1; then
    printf '\n--- uninstall.sh piped through stdin prompts on /dev/tty ---\n'
    prepare_full_root
    assert_service_before "pty uninstall"
    printf 'no\n' > "$ROOT/answers"
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        python3 "$TESTS_DIR/tty_drive.py" --answers "$ROOT/answers" \
        --stdin-file "$REPO_DIR/uninstall.sh" --tty-out "$ROOT/tty.out" \
        --stdout "$ROOT/out" --stderr "$ROOT/err" --timeout 30 -- \
        "$TEST_SHELL_BIN" -s --
    WD_RC=$?
    assert_rc "pty answer 'no' aborts with rc 1" 1 "$WD_RC"
    assert_file_contains "pty prompt asks for literal yes" "$ROOT/tty.out" \
        "remove psiphon-keenetic completely? Type 'yes' to continue:"
    assert_file_contains "pty 'no' prints abort" "$ROOT/err" "uninstall aborted"
    assert_service_running "after pty 'no' service unchanged"
    assert_files_equal "pty 'no' preserved settings" "$ROOT/settings.expected" "$P3_SETTINGS"

    printf 'yes\n' > "$ROOT/answers"
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        python3 "$TESTS_DIR/tty_drive.py" --answers "$ROOT/answers" \
        --stdin-file "$REPO_DIR/uninstall.sh" --tty-out "$ROOT/tty.out" \
        --stdout "$ROOT/out" --stderr "$ROOT/err" --timeout 30 -- \
        "$TEST_SHELL_BIN" -s --
    WD_RC=$?
    assert_rc "pty answer 'yes' uninstalls with rc 0" 0 "$WD_RC"
    assert_file_contains "pty prompt shown before removal" "$ROOT/tty.out" \
        "remove psiphon-keenetic completely? Type 'yes' to continue:"
    assert_file_contains "pty 'yes' reports complete removal" "$ROOT/out" \
        "uninstalled completely: no files, configs, logs or processes remain"
    assert_paths_absent "pty yes uninstall"
    assert_no_psiphon_traces "pty yes uninstall"
    assert_pid_gone "pty uninstall stopped supervisor" "$OLD_SUP"
    assert_pid_gone "pty uninstall stopped client" "$OLD_CLI"
    assert_pid_gone "pty uninstall stopped watchdogd" "$OLD_WD"
    assert_pid_gone "pty uninstall killed orphan" "$ORPHAN_PID"
else
    printf 'note: python3 not available; skipping pty confirmation block\n'
fi

# ---------------------------------------------------------------------------
# 4. uninstall.sh --keep-config keeps only settings.conf and data dir;
#    a following --yes run removes those too (total wipe)
# ---------------------------------------------------------------------------
printf '\n--- uninstall.sh --keep-config and subsequent total wipe ---\n'
prepare_full_root
_old_sup=$OLD_SUP
_old_cli=$OLD_CLI
_old_wd=$OLD_WD
_old_orphan=$ORPHAN_PID
run_standalone --yes --keep-config
assert_rc "uninstall.sh --yes --keep-config exits 0" 0 "$WD_RC"
assert_file_contains "keep-config reports kept paths" "$ROOT/out" "kept"
assert_pid_gone "keep-config standalone stopped supervisor" "$_old_sup"
assert_pid_gone "keep-config standalone stopped client" "$_old_cli"
assert_pid_gone "keep-config standalone stopped watchdogd" "$_old_wd"
assert_pid_gone "keep-config standalone killed orphan" "$_old_orphan"
assert_paths_absent "standalone keep-config"
assert_file_exists "keep-config keeps settings.conf" "$P3_SETTINGS"
assert_files_equal "keep-config preserves settings bytes" "$ROOT/settings.expected" "$P3_SETTINGS"
assert_file_mode "keep-config settings mode 600" "$P3_SETTINGS" "-rw-------"
assert_file_exists "keep-config keeps datastore" "$P3_DATA_DIR"
assert_files_equal "keep-config preserves datastore sentinel" "$ROOT/sentinel.expected" "$P3_DATA_DIR/sentinel.txt"
assert_file_mode "keep-config data dir mode 700" "$P3_DATA_DIR" "drwx------"
assert_eq "keep-config leaves only settings.conf in etc/psiphon" "settings.conf " \
    "$(ls -A "$P3_PREFIX/etc/psiphon" 2>/dev/null | sort | tr '\n' ' ')"
assert_eq "keep-config leaves only data in var/lib/psiphon" "data " \
    "$(ls -A "$P3_PREFIX/var/lib/psiphon" 2>/dev/null | sort | tr '\n' ' ')"
assert_path_gone "keep-config removed temp install leftovers" "$ROOT/tmp/psiphon-install.999"
assert_path_gone "keep-config removed temp update leftovers" "$ROOT/tmp/psiphon-update.999"
run_standalone --yes
assert_rc "total wipe after keep-config exits 0" 0 "$WD_RC"
assert_path_gone "total wipe removed settings.conf" "$P3_SETTINGS"
assert_path_gone "total wipe removed etc/psiphon dir" "$P3_PREFIX/etc/psiphon"
assert_path_gone "total wipe removed var/lib/psiphon dir" "$P3_PREFIX/var/lib/psiphon"
assert_no_psiphon_traces "total wipe after keep-config"

# ---------------------------------------------------------------------------
# 5. CLI `remove` alias performs the same complete cleanup and is idempotent
# ---------------------------------------------------------------------------
printf '\n--- CLI psiphon remove --yes removes everything including orphans ---\n'
prepare_full_root
p3_prepare_cli_copy || exit 1
assert_service_before "CLI remove"
_old_sup=$OLD_SUP
_old_cli=$OLD_CLI
_old_wd=$OLD_WD
_old_orphan=$ORPHAN_PID
run_cli_help_rc=0
"$TEST_SHELL_BIN" "$P3_CLI_PATH" --help > "$ROOT/out" 2> "$ROOT/err" || run_cli_help_rc=$?
assert_rc "CLI --help exits 0 with remove alias" 0 "$run_cli_help_rc"
assert_file_contains "CLI usage lists remove alias" "$ROOT/out" "uninstall|remove [--yes] [--keep-config]"
p3_run_cli remove --bogus
assert_rc "CLI remove unknown arg exits 2" 2 "$WD_RC"
assert_service_running "after remove usage error service"
p3_run_cli remove --yes
assert_rc "CLI remove --yes exits 0" 0 "$WD_RC"
assert_file_contains "CLI remove reports uninstall" "$ROOT/out" "uninstalled psiphon-keenetic"
assert_pid_gone "CLI remove stopped supervisor" "$_old_sup"
assert_pid_gone "CLI remove stopped client" "$_old_cli"
assert_pid_gone "CLI remove stopped watchdogd" "$_old_wd"
assert_pid_gone "CLI remove killed untracked orphan" "$_old_orphan"
assert_paths_absent "CLI remove"
assert_path_gone "CLI remove removed settings dir" "$P3_PREFIX/etc/psiphon"
assert_path_gone "CLI remove removed var dir" "$P3_PREFIX/var/lib/psiphon"
assert_path_gone "CLI remove removed install temp leftover" "$ROOT/tmp/psiphon-install.999"
assert_path_gone "CLI remove removed update temp leftover" "$ROOT/tmp/psiphon-update.999"
assert_no_psiphon_traces "CLI remove"
p3_run_cli remove --yes
assert_rc "second CLI remove is idempotent (exit 0)" 0 "$WD_RC"
assert_no_psiphon_traces "second CLI remove"

# ---------------------------------------------------------------------------
# 6. Packaging/docs: uninstall.sh is a release asset covered by checksums
# ---------------------------------------------------------------------------
printf '\n--- uninstall.sh packaged in workflow and documented ---\n'
assert_file_contains "workflow validates uninstall.sh" \
    "$REPO_DIR/.github/workflows/build-psiphon.yml" "project/uninstall.sh"
assert_file_contains "workflow copies uninstall.sh into release artifact" \
    "$REPO_DIR/.github/workflows/build-psiphon.yml" "cp project/uninstall.sh dist/uninstall.sh"
assert_file_contains "workflow checksums cover uninstall.sh" \
    "$REPO_DIR/.github/workflows/build-psiphon.yml" "install.sh uninstall.sh VERSION > SHA256SUMS"
assert_file_contains "workflow uploads uninstall.sh as release asset" \
    "$REPO_DIR/.github/workflows/build-psiphon.yml" 'uninstall="release/uninstall.sh"'
assert_file_contains "README documents verified standalone uninstall" \
    "$REPO_DIR/README.md" "UNINSTALL_SHA256"
assert_file_contains "README documents uninstall.sh download" \
    "$REPO_DIR/README.md" 'base/uninstall.sh'
assert_file_contains "README documents CLI remove" \
    "$REPO_DIR/README.md" "psiphon remove"

finish_tests
