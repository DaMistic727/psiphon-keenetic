#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# shellcheck disable=SC2012  # ls -i is portable enough for inode checks on macOS/Linux
# Coverage: in-place log rotation preserving inode/open O_APPEND descriptor,
# LOG_KEEP_KB tail copy, LOG_MAX_KB threshold, LOG_KEEP_KB clamp, watchdog.log.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

write_pattern_file() {
    _wpf_file=$1
    _wpf_size=$2
    awk -v n="$_wpf_size" 'BEGIN { for (i = 0; i < n; i++) printf "%c", 65 + (i % 26) }' \
        > "$_wpf_file"
}

file_inode() {
    ls -i "$1" 2>/dev/null | awk '{print $1}'
}

prepare_rotation_case() {
    setup_watchdog_case
    curl_conf_reset
    curl_conf_set wan_cf_rc=7
    curl_conf_set wan_gh_rc=7
    seed_core_state last_success=1000000000 slow_fail_count=0 generation=1
}

# ---------------------------------------------------------------------------
# 1. Open O_APPEND fd + inode preserved across rotation
# ---------------------------------------------------------------------------
printf '\n--- in-place rotation with an open O_APPEND writer ---\n'
prepare_rotation_case
settings_set LOG_MAX_KB 1
settings_set LOG_KEEP_KB 1
mkdir -p "$LOG_DIR"
: > "$LOG_DIR/client.log"
_i=1
while [ "$_i" -le 250 ]; do
    printf 'CLIENT-LINE-%04d\n' "$_i" >> "$LOG_DIR/client.log"
    _i=$((_i + 1))
done
# Hold an open O_APPEND descriptor in this shell for the whole rotation.
exec 9>> "$LOG_DIR/client.log"
printf 'WRITTEN-VIA-OPEN-FD-BEFORE\n' >&9
_inode_before=$(file_inode "$LOG_DIR/client.log")
_size_before=$(wc -c < "$LOG_DIR/client.log" | tr -d ' \t\r\n')
assert_num_ge "client.log seeded above LOG_MAX_KB" "$_size_before" "2048"
tail -c 1024 "$LOG_DIR/client.log" > "$ROOT/expected_tail"
printf 'stale-previous-junk' > "$LOG_DIR/client.log.1"
run_watchdog
assert_rc "core check runs (UPSTREAM_DOWN) during rotation test" 2 "$WD_RC"
_inode_after=$(file_inode "$LOG_DIR/client.log")
assert_eq "active log inode unchanged after rotation" "$_inode_before" "$_inode_after"
assert_file_size "active client.log truncated in place" "$LOG_DIR/client.log" 0
assert_file_size ".1 holds LOG_KEEP_KB bytes" "$LOG_DIR/client.log.1" 1024
assert_files_equal ".1 contains old tail" "$ROOT/expected_tail" "$LOG_DIR/client.log.1"
# Subsequent writes through the SAME open fd must land in the active file.
printf 'WRITTEN-VIA-OPEN-FD-AFTER\n' >&9
exec 9>&-
printf 'WRITTEN-VIA-OPEN-FD-AFTER\n' > "$ROOT/after_expected"
assert_files_equal "new writes via old fd land in active file" \
    "$ROOT/after_expected" "$LOG_DIR/client.log"
assert_eq "inode still unchanged after new writes" "$_inode_before" \
    "$(file_inode "$LOG_DIR/client.log")"
assert_file_contains "active file has post-rotation write" "$LOG_DIR/client.log" \
    "WRITTEN-VIA-OPEN-FD-AFTER"
assert_file_not_contains ".1 does not contain post-rotation write" "$LOG_DIR/client.log.1" \
    "WRITTEN-VIA-OPEN-FD-AFTER"

# ---------------------------------------------------------------------------
# 2. LOG_MAX_KB threshold: exactly max is not rotated, max+1 is rotated
# ---------------------------------------------------------------------------
printf '\n--- LOG_MAX_KB boundary ---\n'
prepare_rotation_case
settings_set LOG_MAX_KB 1
settings_set LOG_KEEP_KB 1
write_pattern_file "$LOG_DIR/client.log" 1024
cp "$LOG_DIR/client.log" "$ROOT/at_max.expected"
rm -f "$LOG_DIR/client.log.1"
run_watchdog
assert_file_size "log of exactly LOG_MAX_KB is not rotated" "$LOG_DIR/client.log" 1024
assert_file_absent "no .1 when size equals LOG_MAX_KB" "$LOG_DIR/client.log.1"
assert_files_equal "active content untouched at threshold" \
    "$ROOT/at_max.expected" "$LOG_DIR/client.log"

write_pattern_file "$LOG_DIR/client.log" 1025
tail -c 1024 "$LOG_DIR/client.log" > "$ROOT/expected_tail_1025"
rm -f "$LOG_DIR/client.log.1"
run_watchdog
assert_file_size "log of LOG_MAX_KB+1 is rotated" "$LOG_DIR/client.log" 0
assert_file_size ".1 size LOG_KEEP_KB for max+1" "$LOG_DIR/client.log.1" 1024
assert_files_equal ".1 tail for max+1" "$ROOT/expected_tail_1025" "$LOG_DIR/client.log.1"

# ---------------------------------------------------------------------------
# 3. LOG_KEEP_KB smaller than LOG_MAX_KB and clamped when > LOG_MAX_KB
# ---------------------------------------------------------------------------
printf '\n--- LOG_KEEP_KB independent from LOG_MAX_KB ---\n'
prepare_rotation_case
settings_set LOG_MAX_KB 2
settings_set LOG_KEEP_KB 1
write_pattern_file "$LOG_DIR/client.log" 3000
tail -c 1024 "$LOG_DIR/client.log" > "$ROOT/expected_tail_keep"
rm -f "$LOG_DIR/client.log.1"
run_watchdog
assert_file_size "active truncated with MAX=2 KEEP=1" "$LOG_DIR/client.log" 0
assert_file_size ".1 keeps KEEP=1 KB not MAX=2 KB" "$LOG_DIR/client.log.1" 1024
assert_files_equal ".1 matches last KEEP bytes" "$ROOT/expected_tail_keep" "$LOG_DIR/client.log.1"

printf '\n--- LOG_KEEP_KB clamped to LOG_MAX_KB ---\n'
prepare_rotation_case
settings_set LOG_MAX_KB 1
settings_set LOG_KEEP_KB 5
write_pattern_file "$LOG_DIR/client.log" 3000
tail -c 1024 "$LOG_DIR/client.log" > "$ROOT/expected_tail_clamp"
rm -f "$LOG_DIR/client.log.1"
run_watchdog
assert_file_size "active truncated with clamped keep" "$LOG_DIR/client.log" 0
assert_file_size ".1 size clamped to LOG_MAX_KB 1 KB" "$LOG_DIR/client.log.1" 1024
assert_files_equal ".1 matches clamped tail" "$ROOT/expected_tail_clamp" \
    "$LOG_DIR/client.log.1"

# ---------------------------------------------------------------------------
# 4. watchdog.log itself rotates in place at check start
# ---------------------------------------------------------------------------
printf '\n--- watchdog.log rotates in place at start ---\n'
prepare_rotation_case
settings_set LOG_MAX_KB 1
settings_set LOG_KEEP_KB 1
write_pattern_file "$LOG_DIR/watchdog.log" 2500
tail -c 1024 "$LOG_DIR/watchdog.log" > "$ROOT/expected_wd_tail"
printf 'stale-wd-junk' > "$LOG_DIR/watchdog.log.1"
run_watchdog
assert_file_size "watchdog.log.1 holds old tail" "$LOG_DIR/watchdog.log.1" 1024
assert_files_equal "watchdog.log.1 matches old tail" "$ROOT/expected_wd_tail" \
    "$LOG_DIR/watchdog.log.1"
_wd_active_size=$(wc -c < "$LOG_DIR/watchdog.log" | tr -d ' \t\r\n')
assert_num_ge "watchdog.log active rewritten after rotation" "$_wd_active_size" "1"
assert_num_le "watchdog.log active below LOG_MAX_KB" "$_wd_active_size" "1024"
assert_file_contains "watchdog.log active contains current check output" \
    "$LOG_DIR/watchdog.log" "psiphon-watchdog"

finish_tests
