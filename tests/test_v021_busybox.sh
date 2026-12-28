#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2012  # ls -A portable directory listing for assertions
# Coverage (v0.2.1): BusyBox tar compatibility without FEATURE_TAR_AUTODETECT
# (deterministic wrapper and, when available, stock BusyBox tar): fresh install,
# update, corrupted archive with valid checksum, unsafe archive layouts and
# member types (traversal, absolute path, symlink, hardlink, FIFO), explicit
# -z on every gzip tar invocation, and bounded/sanitized tar diagnostics.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

ARCHIVE_BASE="psiphon-keenetic-0.1.0-aarch64.tar.gz"
REAL_TAR=$(PATH="$BASE_PATH" command -v tar 2>/dev/null || true)
REAL_OD=$(PATH="$BASE_PATH" command -v od 2>/dev/null || true)
BUSYBOX_BIN=$(PATH="$BASE_PATH" command -v busybox 2>/dev/null || true)
if [ -z "$BUSYBOX_BIN" ] && [ -x /bin/busybox ]; then
    BUSYBOX_BIN=/bin/busybox
fi
TAR_TEST_OLD_PATH=""

restore_test_path() {
    if [ -n "${TAR_TEST_OLD_PATH:-}" ]; then
        PATH=$TAR_TEST_OLD_PATH
        export PATH
        TAR_TEST_OLD_PATH=""
    fi
    unset PSIPHON_TEST_REAL_TAR PSIPHON_TEST_REAL_OD PSIPHON_TEST_TAR_LOG \
        PSIPHON_TEST_TAR_FAIL_MATCH PSIPHON_TEST_TAR_ERROR_FILE
    return 0
}

trap 'restore_test_path; cleanup_all' 0

update_archive_checksum() {
    _uac_name=$1
    _uac_dir="$P3_RELEASE_DIR/v0.1.0"
    _uac_hash=$(p3_sha256_file "$_uac_dir/$_uac_name") || return 1
    awk -v n="$_uac_name" -v h="$_uac_hash" '
        BEGIN { done = 0 }
        $2 == n { print h "  " n; done = 1; next }
        { print }
        END { if (!done) print h "  " n }
    ' "$_uac_dir/SHA256SUMS" > "$_uac_dir/SHA256SUMS.tmp"
    mv -f "$_uac_dir/SHA256SUMS.tmp" "$_uac_dir/SHA256SUMS"
}

make_bad_archive() {
    _mba_kind=$1
    _mba_name="${ARCHIVE_BASE%.tar.gz}"
    _mba_out="$P3_RELEASE_DIR/v0.1.0/$ARCHIVE_BASE"
    if ! command -v python3 >/dev/null 2>&1; then
        fail "python3 is required to build malicious test archives"
        return 1
    fi
    python3 - "$_mba_out" "$_mba_kind" "$_mba_name" <<'PY'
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
        add_file(tar, "/tmp/psiphon-v021-absolute.txt", b"escaped\n")
    elif kind == "symlink":
        info = tarfile.TarInfo(root + "/evil-link")
        info.type = tarfile.SYMTYPE
        info.linkname = "/tmp/psiphon-v021-link"
        tar.addfile(info)
    elif kind == "hardlink":
        info = tarfile.TarInfo(root + "/evil-hardlink")
        info.type = tarfile.LNKTYPE
        info.linkname = root + "/VERSION"
        tar.addfile(info)
    elif kind == "fifo":
        info = tarfile.TarInfo(root + "/evil-fifo")
        info.type = tarfile.FIFOTYPE
        tar.addfile(info)
    else:
        raise SystemExit("unknown kind: " + kind)
PY
    update_archive_checksum "$ARCHIVE_BASE"
}

write_no_autodetect_wrapper() {
    _wnaw_dir="$ROOT/wraptar"
    mkdir -p "$_wnaw_dir"
    cat > "$_wnaw_dir/tar" <<'WRAPPER'
#!/bin/sh
# Deterministic emulation of BusyBox tar built without FEATURE_TAR_AUTODETECT:
# verbose/type inspection of a gzip archive must use an explicit -z flag.
real_tar=${PSIPHON_TEST_REAL_TAR:?}
log_file=${PSIPHON_TEST_TAR_LOG:-}
if [ -n "$log_file" ]; then
    printf '%s\n' "$*" >> "$log_file" 2>/dev/null || true
fi
if [ -n "${PSIPHON_TEST_TAR_FAIL_MATCH:-}" ] && \
   [ -n "${PSIPHON_TEST_TAR_ERROR_FILE:-}" ]; then
    case " $* " in
        *"$PSIPHON_TEST_TAR_FAIL_MATCH"*)
            cat "$PSIPHON_TEST_TAR_ERROR_FILE" >&2
            exit 1
            ;;
    esac
fi
has_z=0
mode=""
archive=""
for arg do
    case "$arg" in
        --gzip) has_z=1 ;;
        -[!-]*)
            flags=${arg#-}
            case "$flags" in *z*) has_z=1 ;; esac
            case "$flags" in *t*) mode=t ;; *x*) mode=x ;; esac
            ;;
        -*) ;;
        *)
            if [ -f "$arg" ]; then
                archive=$arg
            fi
            ;;
    esac
done
if [ -n "$archive" ] && [ "$has_z" = 0 ] && [ -n "$mode" ]; then
    is_gzip=0
    case "$archive" in
        *.gz|*.tgz) is_gzip=1 ;;
    esac
    if [ "$is_gzip" = 0 ] && [ -n "${PSIPHON_TEST_REAL_OD:-}" ]; then
        magic=$(dd if="$archive" bs=1 count=2 2>/dev/null | \
            "$PSIPHON_TEST_REAL_OD" -b 2>/dev/null | awk 'NF > 1 {
                for (i = 2; i <= NF; i++) {
                    if ($i ~ /^[0-7][0-7][0-7]$/) printf "%s", $i
                }
            }')
        case "$magic" in
            037213) is_gzip=1 ;;
        esac
    fi
    if [ "$is_gzip" = 1 ]; then
        printf 'tar: invalid magic\n' >&2
        exit 1
    fi
fi
exec "$real_tar" "$@"
WRAPPER
    chmod 755 "$_wnaw_dir/tar"
}

enable_wrapper_tar() {
    write_no_autodetect_wrapper
    TAR_WRAP_LOG="$ROOT/tar-wrapper.log"
    : > "$TAR_WRAP_LOG"
    PSIPHON_TEST_REAL_TAR="$REAL_TAR"
    PSIPHON_TEST_REAL_OD="$REAL_OD"
    PSIPHON_TEST_TAR_LOG="$TAR_WRAP_LOG"
    export PSIPHON_TEST_REAL_TAR PSIPHON_TEST_REAL_OD PSIPHON_TEST_TAR_LOG
    TAR_TEST_OLD_PATH=$PATH
    PATH="$ROOT/wraptar:$PATH"
    export PATH
    assert_eq "no-autodetect wrapper tar is first in PATH" \
        "$ROOT/wraptar/tar" "$(command -v tar)"
}

enable_stock_busybox_tar() {
    mkdir -p "$ROOT/busyboxbin"
    ln -s "$BUSYBOX_BIN" "$ROOT/busyboxbin/tar"
    TAR_TEST_OLD_PATH=$PATH
    PATH="$ROOT/busyboxbin:$PATH"
    export PATH
    assert_eq "stock BusyBox tar is first in PATH" \
        "$ROOT/busyboxbin/tar" "$(command -v tar)"
    if tar --help 2>&1 | grep -F -q "BusyBox"; then
        pass "selected tar identifies as BusyBox"
    else
        fail "selected tar identifies as BusyBox"
    fi
}

test_install_and_update_with_wrapper() {
    p3_root_new
    p3_make_release 0.1.0 working
    p3_make_release 0.2.0 working
    p3_set_latest 0.1.0
    enable_wrapper_tar
    p3_run_install --version 0.1.0
    assert_rc "no-autodetect tar: install exits 0" 0 "$WD_RC"
    assert_contains "no-autodetect tar: install reports version" \
        "$(cat "$ROOT/out")" "installed psiphon-keenetic 0.1.0 (aarch64)"
    p3_assert_current_version "no-autodetect tar install" 0.1.0
    p3_assert_installed_links "no-autodetect tar install" 0.1.0
    assert_service_running "no-autodetect tar install"
    assert_file_contains "no-autodetect tar: list used -tzf" \
        "$TAR_WRAP_LOG" "-tzf "
    assert_file_contains "no-autodetect tar: verbose inspection used -tzvf" \
        "$TAR_WRAP_LOG" "-tzvf "
    assert_file_contains "no-autodetect tar: extraction used -xzf" \
        "$TAR_WRAP_LOG" "-xzf "
    assert_file_not_contains "no-autodetect tar: no verbose tar without -z" \
        "$TAR_WRAP_LOG" "-tvf "
    p3_assert_no_temp_leftovers "no-autodetect tar install"

    : > "$TAR_WRAP_LOG"
    p3_clear_mock_logs
    p3_run_cli update --version 0.2.0
    assert_rc "no-autodetect tar: update exits 0" 0 "$WD_RC"
    assert_contains "no-autodetect tar: update reports old -> new" \
        "$(combined_output)" "updated psiphon-keenetic 0.1.0 -> 0.2.0"
    p3_assert_current_version "no-autodetect tar update" 0.2.0
    p3_assert_installed_links "no-autodetect tar update" 0.2.0
    assert_service_running "no-autodetect tar update"
    assert_file_contains "no-autodetect tar: update verbose inspection used -tzvf" \
        "$TAR_WRAP_LOG" "-tzvf "
    assert_file_not_contains "no-autodetect tar: update did not use -tvf" \
        "$TAR_WRAP_LOG" "-tvf "
    p3_assert_no_temp_leftovers "no-autodetect tar update"
    restore_test_path
    p3_stop_service
}

test_corrupted_archive_with_wrapper() {
    p3_root_new
    p3_make_release 0.1.0 working
    p3_set_latest 0.1.0
    printf 'corrupted-archive-bytes\n' \
        > "$P3_RELEASE_DIR/v0.1.0/$ARCHIVE_BASE"
    update_archive_checksum "$ARCHIVE_BASE"
    enable_wrapper_tar
    p3_run_install --version 0.1.0
    assert_rc "corrupted archive with valid checksum exits 1" 1 "$WD_RC"
    assert_contains "corrupted archive reports list failure" \
        "$(combined_output)" "failed to list archive $ARCHIVE_BASE"
    assert_file_contains "corrupted archive listing used explicit -tzf" \
        "$TAR_WRAP_LOG" "-tzf "
    assert_path_gone "corrupted archive created no current pointer" \
        "$P3_CURRENT_FILE"
    assert_path_gone "corrupted archive created no version directory" \
        "$P3_LIB_DIR/0.1.0"
    p3_assert_no_temp_leftovers "corrupted archive"
    restore_test_path
}

test_unsafe_archives_with_wrapper() {
    for _kind in traversal absolute symlink hardlink fifo; do
        p3_root_new
        p3_make_release 0.1.0 working
        p3_set_latest 0.1.0
        make_bad_archive "$_kind"
        enable_wrapper_tar
        p3_run_install --version 0.1.0
        assert_rc "unsafe archive ($_kind) exits 1" 1 "$WD_RC"
        _comb=$(combined_output)
        case "$_kind" in
            traversal|absolute)
                if printf '%s\n' "$_comb" | \
                    grep -E -i -q 'unsafe archive layout|unsafe path|unexpected path'; then
                    pass "unsafe archive ($_kind) rejected by path validation"
                else
                    fail "unsafe archive ($_kind) rejected by path validation"
                fi
                ;;
            *)
                assert_contains "unsafe archive ($_kind) rejected by member type validation" \
                    "$_comb" "unsafe archive member type"
                assert_file_contains "unsafe archive ($_kind) inspected with -tzvf" \
                    "$TAR_WRAP_LOG" "-tzvf "
                ;;
        esac
        assert_path_gone "unsafe archive ($_kind) created no current pointer" \
            "$P3_CURRENT_FILE"
        assert_path_gone "unsafe archive ($_kind) created no version directory" \
            "$P3_LIB_DIR/0.1.0"
        assert_path_gone "unsafe archive ($_kind) did not extract escape file" \
            "$P3_LIB_DIR/escaped.txt"
        assert_path_gone "unsafe archive ($_kind) did not extract absolute file" \
            "/tmp/psiphon-v021-absolute.txt"
        p3_assert_no_temp_leftovers "unsafe archive ($_kind)"
        restore_test_path
        p3_stop_service
    done
}

test_sanitized_tar_diagnostic() {
    p3_root_new
    p3_make_release 0.1.0 working
    p3_set_latest 0.1.0
    enable_wrapper_tar
    if ! command -v python3 >/dev/null 2>&1; then
        fail "python3 is required for hostile tar diagnostic fixture"
        restore_test_path
        return 0
    fi
    python3 - "$ROOT/hostile.err" <<'PY'
import sys

with open(sys.argv[1], "wb") as out:
    out.write(b"\x1b[31mEVE\x1b[0m\x07" + b"A" * 300 + b"\nsecond line\n")
PY
    PSIPHON_TEST_TAR_FAIL_MATCH="-tzf"
    PSIPHON_TEST_TAR_ERROR_FILE="$ROOT/hostile.err"
    export PSIPHON_TEST_TAR_FAIL_MATCH PSIPHON_TEST_TAR_ERROR_FILE
    p3_run_install --version 0.1.0
    assert_rc "tar failure with hostile stderr exits 1" 1 "$WD_RC"
    _comb=$(combined_output)
    assert_contains "tar failure includes archive name and detail" \
        "$_comb" "failed to list archive $ARCHIVE_BASE:"
    assert_contains "tar diagnostic keeps readable text" "$_comb" "EVE"
    _esc=$(printf '\033')
    _bel=$(printf '\007')
    case "$_comb" in
        *"$_esc"*|*"$_bel"*)
            fail "tar diagnostic strips control characters"
            ;;
        *)
            pass "tar diagnostic strips control characters"
            ;;
    esac
    _long_a=$(printf '%200s' '' | tr ' ' A)
    assert_not_contains "tar diagnostic truncates long output" "$_comb" "$_long_a"
    assert_not_contains "tar diagnostic shows only the first line" \
        "$_comb" "second line"
    _err_bytes=$(wc -c < "$ROOT/err" 2>/dev/null | tr -d ' \t\r\n')
    assert_num_le "tar diagnostic stays bounded" "$_err_bytes" 400
    assert_path_gone "tar failure created no current pointer" "$P3_CURRENT_FILE"
    assert_path_gone "tar failure created no version directory" "$P3_LIB_DIR/0.1.0"
    restore_test_path
}

test_stock_busybox_tar() {
    if [ -z "$BUSYBOX_BIN" ] || [ ! -x "$BUSYBOX_BIN" ]; then
        if [ "${PSIPHON_REQUIRE_BUSYBOX_TAR:-0}" = "1" ]; then
            fail "BusyBox binary required for stock BusyBox tar test"
        else
            printf 'SKIP: BusyBox binary not available; stock BusyBox tar test skipped\n'
        fi
        return 0
    fi
    _probe_dir=$(mktemp -d "$TEST_BASE/bbprobe.XXXXXX") || return 1
    ln -s "$BUSYBOX_BIN" "$_probe_dir/tar"
    if ! "$_probe_dir/tar" --help 2>&1 | grep -F -q "BusyBox"; then
        rm -rf "$_probe_dir"
        if [ "${PSIPHON_REQUIRE_BUSYBOX_TAR:-0}" = "1" ]; then
            fail "BusyBox tar applet is required for stock BusyBox tar test"
        else
            printf 'SKIP: BusyBox tar applet not available\n'
        fi
        return 0
    fi
    rm -rf "$_probe_dir"

    p3_root_new
    p3_make_release 0.1.0 working
    p3_make_release 0.2.0 working
    p3_set_latest 0.2.0
    enable_stock_busybox_tar
    p3_run_install --version 0.1.0
    assert_rc "stock BusyBox tar: install exits 0" 0 "$WD_RC"
    p3_assert_current_version "stock BusyBox tar install" 0.1.0
    p3_assert_installed_links "stock BusyBox tar install" 0.1.0
    assert_service_running "stock BusyBox tar install"
    p3_run_cli update --version 0.2.0
    assert_rc "stock BusyBox tar: update exits 0" 0 "$WD_RC"
    p3_assert_current_version "stock BusyBox tar update" 0.2.0
    p3_assert_installed_links "stock BusyBox tar update" 0.2.0
    assert_service_running "stock BusyBox tar update"
    p3_assert_no_temp_leftovers "stock BusyBox tar update"
    restore_test_path
    p3_stop_service

    for _kind in symlink hardlink; do
        p3_root_new
        p3_make_release 0.1.0 working
        p3_set_latest 0.1.0
        make_bad_archive "$_kind"
        enable_stock_busybox_tar
        p3_run_install --version 0.1.0
        assert_rc "stock BusyBox tar: unsafe archive ($_kind) exits 1" 1 "$WD_RC"
        assert_contains "stock BusyBox tar: unsafe archive ($_kind) rejected" \
            "$(combined_output)" "unsafe archive member type"
        assert_path_gone "stock BusyBox tar: unsafe ($_kind) no current" \
            "$P3_CURRENT_FILE"
        assert_path_gone "stock BusyBox tar: unsafe ($_kind) no version dir" \
            "$P3_LIB_DIR/0.1.0"
        restore_test_path
        p3_stop_service
    done

    p3_root_new
    p3_make_release 0.1.0 working
    p3_set_latest 0.1.0
    printf 'corrupted-archive-bytes\n' > "$P3_RELEASE_DIR/v0.1.0/$ARCHIVE_BASE"
    update_archive_checksum "$ARCHIVE_BASE"
    enable_stock_busybox_tar
    p3_run_install --version 0.1.0
    assert_rc "stock BusyBox tar: corrupted archive exits 1" 1 "$WD_RC"
    assert_contains "stock BusyBox tar: corrupted archive reports list failure" \
        "$(combined_output)" "failed to list archive $ARCHIVE_BASE"
    assert_path_gone "stock BusyBox tar: corrupted archive no current" "$P3_CURRENT_FILE"
    assert_path_gone "stock BusyBox tar: corrupted archive no version dir" \
        "$P3_LIB_DIR/0.1.0"
    restore_test_path
    p3_stop_service
}

printf '\n--- deterministic BusyBox tar without FEATURE_TAR_AUTODETECT ---\n'
assert_file_exists "real tar available for wrapper delegation" "$REAL_TAR"
test_install_and_update_with_wrapper
test_corrupted_archive_with_wrapper
test_unsafe_archives_with_wrapper
test_sanitized_tar_diagnostic

printf '\n--- stock BusyBox tar installer compatibility ---\n'
test_stock_busybox_tar

finish_tests
