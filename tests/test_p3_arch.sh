#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2012  # ls -A portable directory listing for assertions
# Coverage (Phase 3): architecture detection for all four targets via
# `opkg print-architecture` tokens and `uname -m` fallback (including ambiguous
# mips resolved with mock od ELF byte 5: 1->mipsel, 2->mips); selected archive
# name and installed manifest ARCH; unsupported architecture/od failures.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

grep_i() {
    grep -i -E -q -e "$1" 2>/dev/null
}

prepare_arch_root() {
    p3_root_new
    p3_make_release 0.1.0 working
    p3_set_latest 0.1.0
}

assert_arch_installed() {
    _aai_desc=$1
    _aai_arch=$2
    p3_clear_mock_logs
    p3_run_install --version 0.1.0
    assert_rc "$_aai_desc: install exits 0" 0 "$WD_RC"
    assert_contains "$_aai_desc: reports installed arch" "$(cat "$ROOT/out")" \
        "installed psiphon-keenetic 0.1.0 (${_aai_arch})"
    assert_file_contains "$_aai_desc: manifest ARCH=${_aai_arch}" \
        "$P3_LIB_DIR/0.1.0/manifest" "ARCH=${_aai_arch}"
    assert_file_contains "$_aai_desc: selected ${_aai_arch} archive" \
        "$P3_MOCKCONF/curl.log" \
        "psiphon-keenetic-0.1.0-${_aai_arch}.tar.gz"
    p3_assert_current_version "$_aai_desc" 0.1.0
    p3_stop_service
}

assert_arch_failed() {
    _aaf_desc=$1
    p3_clear_mock_logs
    p3_run_install --version 0.1.0
    assert_rc "$_aaf_desc: install exits 1" 1 "$WD_RC"
    _aaf_comb=$(combined_output)
    if printf '%s\n' "$_aaf_comb" | grep_i 'arch|unsupported|unknown'; then
        pass "$_aaf_desc: prints architecture error"
    else
        fail "$_aaf_desc: prints architecture error"
    fi
    assert_eq "$_aaf_desc: no download attempted" "0" \
        "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"
    assert_path_gone "$_aaf_desc: no current pointer" "$P3_CURRENT_FILE"
    assert_path_gone "$_aaf_desc: no settings.conf" "$P3_SETTINGS"
    _aaf_lib=""
    if [ -d "$P3_LIB_DIR" ]; then
        _aaf_lib=$(ls -A "$P3_LIB_DIR" 2>/dev/null | tr '\n' ' ')
    fi
    assert_eq "$_aaf_desc: no version directory" "" "$_aaf_lib"
    p3_assert_no_temp_leftovers "$_aaf_desc"
}

# ---------------------------------------------------------------------------
# 1. opkg print-architecture token detection for all four targets
# ---------------------------------------------------------------------------
printf '\n--- architecture via opkg print-architecture tokens ---\n'

prepare_arch_root
p3_conf_set uname_m armv7
printf 'arch x86_64 10\narch all 1\narch aarch64 20\n' > \
    "$P3_MOCKCONF/opkg_arch_output"
assert_arch_installed "opkg aarch64 token (first supported match)" aarch64

prepare_arch_root
p3_conf_set uname_m aarch64
p3_conf_set opkg_arch_output "arch armv7 10"
assert_arch_installed "opkg armv7 token" armv7

prepare_arch_root
p3_conf_set uname_m mips
p3_conf_set opkg_arch_output "arch mipsel 10"
assert_arch_installed "opkg mipsel token" mipsel

prepare_arch_root
p3_conf_set uname_m mipsel
p3_conf_set opkg_arch_output "arch mips 10"
assert_arch_installed "opkg mips token excluding mipsel" mips

# ---------------------------------------------------------------------------
# 2. uname -m fallback when opkg output has only unsupported tokens
# ---------------------------------------------------------------------------
printf '\n--- architecture via uname -m fallback ---\n'

prepare_arch_root
p3_conf_set opkg_arch_output "arch x86_64 10"
p3_conf_set uname_m aarch64
assert_arch_installed "uname fallback aarch64" aarch64

prepare_arch_root
p3_conf_set opkg_arch_output "arch x86_64 10"
p3_conf_set uname_m armv7l
assert_arch_installed "uname fallback armv7l -> armv7" armv7

prepare_arch_root
p3_conf_set opkg_arch_output "arch x86_64 10"
p3_conf_set uname_m mipsel
assert_arch_installed "uname fallback mipsel" mipsel

# Ambiguous uname mips with od ELF endianness byte 1 -> mipsel.
prepare_arch_root
p3_conf_set opkg_arch_output "arch x86_64 10"
p3_conf_set uname_m mips
p3_conf_set od_byte 1
assert_arch_installed "uname mips + od byte 1 -> mipsel" mipsel
assert_file_contains "mips ambiguity called od with BusyBox -b format" "$P3_MOCKCONF/od.log" "args=-b"
assert_file_not_contains "mips ambiguity avoided GNU-only od flags" "$P3_MOCKCONF/od.log" "-A"

# Ambiguous uname mips with od ELF endianness byte 2 -> mips.
prepare_arch_root
p3_conf_set opkg_arch_output "arch x86_64 10"
p3_conf_set uname_m mips
p3_conf_set od_byte 2
assert_arch_installed "uname mips + od byte 2 -> mips" mips
assert_file_contains "mips big-endian detection called od with BusyBox -b" "$P3_MOCKCONF/od.log" "args=-b"

# ---------------------------------------------------------------------------
# 3. Unsupported architecture and invalid/unavailable MIPS endianness fail
# ---------------------------------------------------------------------------
printf '\n--- unsupported architecture failures ---\n'

prepare_arch_root
p3_conf_set opkg_arch_output "arch x86_64 10"
p3_conf_set uname_m riscv64
assert_arch_failed "unsupported opkg+uname architecture"

prepare_arch_root
p3_conf_set opkg_arch_fail 1
p3_conf_set uname_m x86_64
assert_arch_failed "opkg failure + unsupported uname"

prepare_arch_root
p3_conf_set opkg_arch_output "arch x86_64 10"
p3_conf_set uname_m mips
p3_conf_set od_byte 9
assert_arch_failed "mips ambiguous with invalid od byte"

prepare_arch_root
p3_conf_set opkg_arch_output "arch x86_64 10"
p3_conf_set uname_m mips
p3_conf_set od_fail 1
assert_arch_failed "mips ambiguous with unavailable od"

finish_tests
