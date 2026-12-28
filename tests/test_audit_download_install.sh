#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 06 audit findings:
# - A-48: README install/uninstall instructions do not pipe curl directly into sh
# - A-49: README psiphon-probe snippet uses mktemp, set -eu, exact single-line SHA-256, atomic mv
# - A-50: install.sh and bin/psiphon curl downloads pass -q first and --proto/--proto-redir =https
# - A-73: install.sh requires executable opkg for running opkg, surfaces opkg errors, keeps ELF sample

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

# ---------------------------------------------------------------------------
# A-48 & A-49: README download and verification snippets
# ---------------------------------------------------------------------------
printf '\n--- A-48 & A-49: README safe download/install instructions ---\n'

if grep -E '\|\s*sh([[:space:]]|$)' "$REPO_DIR/README.md" >/dev/null 2>&1; then
    fail "A-48: README.md must not contain curl ... | sh instructions"
else
    pass "A-48: README.md contains no pipe-to-sh instructions"
fi
assert_file_contains "A-48: README install documents INSTALL_SHA256 verification" \
    "$REPO_DIR/README.md" "INSTALL_SHA256"
assert_file_contains "A-48: README uninstall documents UNINSTALL_SHA256 verification" \
    "$REPO_DIR/README.md" "UNINSTALL_SHA256"
assert_file_contains "A-48: README documents --proto '=https'" \
    "$REPO_DIR/README.md" "--proto '=https'"
assert_file_contains "A-48: README documents --proto-redir '=https'" \
    "$REPO_DIR/README.md" "--proto-redir '=https'"

assert_file_contains "A-49: README probe snippet uses set -eu" \
    "$REPO_DIR/README.md" "set -eu"
assert_file_contains "A-49: README probe snippet checks single exact SHA256SUMS line" \
    "$REPO_DIR/README.md" 'END { if (n != 1) exit 1 }'
if grep -F 'grep "psiphon-probe-' "$REPO_DIR/README.md" >/dev/null 2>&1; then
    fail "A-49: README probe snippet must not use loose grep for SHA256SUMS"
else
    pass "A-49: README probe snippet does not use loose grep for SHA256SUMS"
fi
if grep -F '/tmp/SHA256SUMS' "$REPO_DIR/README.md" >/dev/null 2>&1; then
    fail "A-49: README probe snippet must not use shared /tmp/SHA256SUMS"
else
    pass "A-49: README probe snippet avoids shared /tmp/SHA256SUMS"
fi
if grep -F 'install -m 755' "$REPO_DIR/README.md" >/dev/null 2>&1; then
    fail "A-49: README probe snippet must not rely on non-BusyBox install applet"
else
    pass "A-49: README probe snippet avoids install applet"
fi

# ---------------------------------------------------------------------------
# A-50: curl downloads enforce -q first and --proto/--proto-redir =https
# ---------------------------------------------------------------------------
printf '\n--- A-50: curl enforces -q first and HTTPS-only proto/proto-redir ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_make_release 0.4.1 working
p3_set_latest 0.4.1
p3_clear_mock_logs

p3_run_install --version 0.4.0
assert_rc "A-50: install 0.4.0 exits 0" 0 "$WD_RC"

_a50_install_calls=$(count_in_file "$P3_MOCKCONF/curl.log" "url=")
if [ "$_a50_install_calls" -ge 2 ]; then
    pass "A-50: install.sh made $_a50_install_calls curl calls"
else
    fail "A-50: expected >=2 curl calls during install, got $_a50_install_calls"
fi

_a50_bad=0
while IFS= read -r _line; do
    case "$_line" in
        *'args=-q '*'--proto =https '*'--proto-redir =https '*' -- '*) ;;
        *)
            _a50_bad=1
            printf '  bad curl line: %s\n' "$_line" >&2
            ;;
    esac
done < "$P3_MOCKCONF/curl.log"
assert_eq "A-50: all install.sh curl calls have -q first, HTTPS-only proto/redir, and --" "0" "$_a50_bad"

# Check bin/psiphon update --check (latest VERSION fetch)
p3_clear_mock_logs
p3_run_cli update --check
assert_rc "A-50: psiphon update --check exits 0" 0 "$WD_RC"
assert_eq "A-50: update --check made 1 curl call" "1" "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
_a50_chk_line=$(cat "$P3_MOCKCONF/curl.log")
case "$_a50_chk_line" in
    *'args=-q '*'--proto =https '*'--proto-redir =https '*' -- '*)
        pass "A-50: update --check curl uses -q first and HTTPS-only proto/redir" ;;
    *)
        fail "A-50: update --check curl missing hardened flags: $_a50_chk_line" ;;
esac

# Check bin/psiphon update (cli_fetch_url for install.sh + SHA256SUMS + install.sh fetches)
p3_clear_mock_logs
p3_run_cli update --version 0.4.1
assert_rc "A-50: psiphon update --version 0.4.1 exits 0" 0 "$WD_RC"
_a50_upd_calls=$(count_in_file "$P3_MOCKCONF/curl.log" "url=")
if [ "$_a50_upd_calls" -ge 4 ]; then
    pass "A-50: update made $_a50_upd_calls curl calls"
else
    fail "A-50: expected >=4 curl calls during update, got $_a50_upd_calls"
fi
_a50_bad=0
while IFS= read -r _line; do
    case "$_line" in
        *'args=-q '*'--proto =https '*'--proto-redir =https '*' -- '*) ;;
        *)
            _a50_bad=1
            printf '  bad update curl line: %s\n' "$_line" >&2
            ;;
    esac
done < "$P3_MOCKCONF/curl.log"
assert_eq "A-50: all update curl calls have -q first, HTTPS-only proto/redir, and --" "0" "$_a50_bad"
p3_stop_service

# ---------------------------------------------------------------------------
# A-73: non-executable $PREFIX/bin/opkg and surfaced opkg errors
# ---------------------------------------------------------------------------
printf '\n--- A-73: opkg executability check and error visibility ---\n'

# Helper: build a mockbin directory without opkg (and optionally without curl)
make_no_opkg_bin() {
    _nob_dir=$1
    _nob_keep_curl=$2
    rm -rf "$_nob_dir"
    mkdir -p "$_nob_dir"
    for _nob_t in uname od df id ps date; do
        ln -sf "$P3_MOCKBIN/$_nob_t" "$_nob_dir/$_nob_t"
    done
    if [ "$_nob_keep_curl" = 1 ]; then
        ln -sf "$P3_MOCKCURLBIN/curl" "$_nob_dir/curl"
    fi
}

# Case 1: non-executable $PREFIX/bin/opkg + missing curl -> explicit error, does NOT run opkg
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
mkdir -p "$P3_PREFIX/bin"
printf '#!/bin/sh\necho SHOULD_NOT_RUN > "%s/opkg_ran"\nexit 0\n' "$ROOT" > "$P3_PREFIX/bin/opkg"
chmod 644 "$P3_PREFIX/bin/opkg"
make_no_opkg_bin "$ROOT/no_opkg_nocurl" 0
_saved_path=$PATH
PATH="$ROOT/no_opkg_nocurl:$P3_SYSTEM_ALLOWED"
export PATH
p3_run_install --version 0.4.0
PATH=$_saved_path
export PATH
assert_rc "A-73 case1: non-executable opkg with missing curl exits 1" 1 "$WD_RC"
assert_contains "A-73 case1: error explains opkg is not executable" "$(combined_output)" "not executable"
assert_file_absent "A-73 case1: non-executable opkg was not executed" "$ROOT/opkg_ran"

# Case 2: non-executable $PREFIX/bin/opkg + preinstalled curl & CA + uname aarch64 -> succeeds with warning
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_conf_set uname_m aarch64
mkdir -p "$P3_PREFIX/bin"
printf 'FAKE_ELF_BYTES\n' > "$P3_PREFIX/bin/opkg"
chmod 644 "$P3_PREFIX/bin/opkg"
make_no_opkg_bin "$ROOT/no_opkg_withcurl" 1
_saved_path=$PATH
PATH="$ROOT/no_opkg_withcurl:$P3_SYSTEM_ALLOWED"
export PATH
p3_run_install --version 0.4.0
PATH=$_saved_path
export PATH
assert_rc "A-73 case2: non-executable opkg with preinstalled curl+CA succeeds" 0 "$WD_RC"
assert_contains "A-73 case2: warning mentions opkg is not executable" "$(combined_output)" "not executable"
p3_stop_service

# Case 3: non-executable $PREFIX/bin/opkg still usable as MIPS ELF endianness sample
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_conf_set uname_m mips
p3_conf_set od_byte 1
mkdir -p "$P3_PREFIX/bin"
printf 'FAKE_MIPS_ELF\n' > "$P3_PREFIX/bin/opkg"
chmod 644 "$P3_PREFIX/bin/opkg"
make_no_opkg_bin "$ROOT/no_opkg_mips" 1
_saved_path=$PATH
PATH="$ROOT/no_opkg_mips:$P3_SYSTEM_ALLOWED"
export PATH
p3_run_install --version 0.4.0
PATH=$_saved_path
export PATH
assert_rc "A-73 case3: non-executable opkg works as MIPS ELF sample" 0 "$WD_RC"
assert_file_contains "A-73 case3: od used BusyBox -b format for PREFIX/bin/opkg" "$P3_MOCKCONF/od.log" "args=-b"
assert_file_not_contains "A-73 case3: od did not use GNU-only flags" "$P3_MOCKCONF/od.log" "-A"
p3_stop_service

# Case 4: executable opkg fails update/install -> stderr error is surfaced (not swallowed)
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_conf_set opkg_update_rc 1
p3_conf_set opkg_install_rc 1
_saved_path=$PATH
PATH="$P3_MOCKBIN:$P3_SYSTEM_ALLOWED"
export PATH
p3_run_install --version 0.4.0
PATH=$_saved_path
export PATH
assert_rc "A-73 case4: failing opkg with missing curl exits 1" 1 "$WD_RC"
assert_contains "A-73 case4: opkg update failure surfaced on stderr" "$(combined_output)" "opkg update failed"
assert_contains "A-73 case4: opkg install failure surfaced on stderr" "$(combined_output)" "opkg install curl ca-certificates failed"

# ---------------------------------------------------------------------------
# A-70 (targeted): installer and CLI update verify VERSION and reject duplicate SHA256SUMS
# ---------------------------------------------------------------------------
printf '\n--- A-70 (targeted): installer & CLI update VERSION verification and SHA256SUMS integrity ---\n'

# Case 1a: tampered latest/VERSION (extra line) rejected
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
printf '0.4.0\ntampered-extra-line\n' > "$P3_RELEASE_DIR/latest/VERSION"
p3_run_install
assert_ne "A-70 case1a: install.sh rejects multi-line latest/VERSION" "0" "$WD_RC"
assert_contains "A-70 case1a: stderr reports VERSION error" "$(combined_output)" "VERSION"
assert_path_gone "A-70 case1a: no current pointer written" "$P3_CURRENT_FILE"

# Case 1b: single-line latest/VERSION with leading 'v' (different bytes -> SHA256 mismatch against SHA256SUMS)
printf 'v0.4.0\n' > "$P3_RELEASE_DIR/latest/VERSION"
p3_run_install
assert_ne "A-70 case1b: install.sh rejects single-line latest/VERSION with SHA256 mismatch" "0" "$WD_RC"
assert_contains "A-70 case1b: stderr reports checksum mismatch for VERSION" "$(combined_output)" "checksum mismatch for VERSION"
assert_path_gone "A-70 case1b: no current pointer written on VERSION SHA256 mismatch" "$P3_CURRENT_FILE"

# Case 2: archive internal VERSION file content mismatch rejected even with valid archive SHA-256
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
_a70_ar="$P3_RELEASE_DIR/v0.4.0/psiphon-keenetic-0.4.0-aarch64.tar.gz"
_a70_td=$(mktemp -d "${TMPDIR:-/tmp}/a70v.XXXXXX")
tar -xzf "$_a70_ar" -C "$_a70_td"
printf '0.3.9\n' > "$_a70_td/psiphon-keenetic-0.4.0-aarch64/VERSION"
COPYFILE_DISABLE=1 tar -czf "$_a70_ar" -C "$_a70_td" "psiphon-keenetic-0.4.0-aarch64"
rm -rf "$_a70_td"
_a70_h=$(p3_sha256_file "$_a70_ar")
awk -v h="$_a70_h" -v n="psiphon-keenetic-0.4.0-aarch64.tar.gz" '
    $2 == n { print h "  " n; next } { print }
' "$P3_RELEASE_DIR/v0.4.0/SHA256SUMS" > "$P3_RELEASE_DIR/v0.4.0/SHA256SUMS.tmp"
mv -f "$P3_RELEASE_DIR/v0.4.0/SHA256SUMS.tmp" "$P3_RELEASE_DIR/v0.4.0/SHA256SUMS"
p3_run_install --version 0.4.0
assert_ne "A-70 case2: install.sh rejects archive with mismatched internal VERSION" "0" "$WD_RC"
assert_contains "A-70 case2: stderr reports VERSION mismatch" "$(combined_output)" "VERSION"
assert_path_gone "A-70 case2: no current pointer written" "$P3_CURRENT_FILE"

# Case 3: duplicate conflicting SHA256SUMS entry rejected by install.sh
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
printf '0000000000000000000000000000000000000000000000000000000000000000  psiphon-keenetic-0.4.0-aarch64.tar.gz\n' \
    >> "$P3_RELEASE_DIR/v0.4.0/SHA256SUMS"
p3_run_install --version 0.4.0
assert_ne "A-70 case3: install.sh rejects duplicate SHA256SUMS entry for archive" "0" "$WD_RC"
assert_path_gone "A-70 case3: no current pointer written" "$P3_CURRENT_FILE"

# Case 4: psiphon update (latest) rejects single-line latest/VERSION with SHA256 mismatch against SHA256SUMS
p3_root_new
p3_make_release 0.4.0 working
p3_make_release 0.4.1 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0 --no-watchdog
assert_rc "A-70 case4 prep: install 0.4.0 exits 0" 0 "$WD_RC"
printf 'v0.4.1\n' > "$P3_RELEASE_DIR/latest/VERSION"
p3_run_cli update
assert_ne "A-70 case4: psiphon update rejects tampered latest/VERSION against SHA256SUMS" "0" "$WD_RC"
assert_contains "A-70 case4: stderr reports checksum mismatch for VERSION" "$(combined_output)" "checksum mismatch for VERSION"
assert_eq "A-70 case4: current stayed at 0.4.0" "0.4.0" "$(cat "$P3_CURRENT_FILE")"
p3_stop_service

finish_tests
