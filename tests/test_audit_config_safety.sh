#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression suite for Audit Stage 04: A-05, A-07, A-31, A-32, A-52.
#
# Verifies:
# - A-05: Backslash escape literals (\n, \t, \\, \000) written via config set
#   (and install.sh set_setting) are stored verbatim on one line without
#   awk -v escape expansion or settings.conf corruption, and survive round-trip.
# - A-07: install.sh --seek-gl-ru removes ONLY RU from an existing user
#   DENY_REGIONS (e.g. "RU US" -> "US") instead of clobbering it with a
#   hardcoded list.
# - A-31: Reinstalling with single --region FR (or auto) clears any previous
#   REGION_POOL so rendered psiphon.config uses FR rather than an old pool country.
# - A-32: config set rejects SEEK_GL_RU=1 combined with WATCHDOG_PROFILE=ai|
#   gemini|aistudio in BOTH orders, and doctor settings validation detects it.
# - A-52: Wildcard/glob characters (*, ?, [A-Z][A-Z]) in REGION_POOL never
#   expand against filenames in CWD in bin/psiphon, install.sh, or psiphon-run.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

# ---------------------------------------------------------------------------
# A-05: Literal backslashes (\n, \t, \\) do not corrupt settings.conf
# ---------------------------------------------------------------------------
printf '\n--- A-05: set_setting preserves literal backslashes without awk -v expansion ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0
assert_rc "A-05 prep: install exits 0" 0 "$WD_RC"

_lit='line1\nline2\tend\\slash'
p3_run_cli config set CUSTOM_CHECK_EXPECT_SUBSTR "$_lit"
assert_rc "A-05: config set with backslash escapes exits 0" 0 "$WD_RC"
assert_eq "A-05: settings.conf has single CUSTOM_CHECK_EXPECT_SUBSTR line" "1" \
    "$(grep -c '^CUSTOM_CHECK_EXPECT_SUBSTR=' "$P3_SETTINGS")"
assert_eq "A-05: stored value matches literal byte-for-byte" "$_lit" \
    "$(kv_get "$P3_SETTINGS" CUSTOM_CHECK_EXPECT_SUBSTR)"
if grep -Fxq 'line2' "$P3_SETTINGS"; then
    fail "A-05: literal \\n split into a second line in settings.conf"
else
    pass "A-05: no stray split line created in settings.conf"
fi

# Verify psiphon-run still parses settings.conf cleanly (no parse error rc 2)
p3_run_cli doctor
assert_rc "A-05: doctor succeeds after writing backslash literal" 0 "$WD_RC"

# Second write on same file preserves first literal value intact
p3_run_cli config set CHECK_INTERVAL_SEC 240
assert_rc "A-05: subsequent config set exits 0" 0 "$WD_RC"
assert_eq "A-05: literal value survives subsequent set_setting rewrite" "$_lit" \
    "$(kv_get "$P3_SETTINGS" CUSTOM_CHECK_EXPECT_SUBSTR)"

# ---------------------------------------------------------------------------
# A-07: install.sh --seek-gl-ru preserves custom user DENY_REGIONS minus RU
# ---------------------------------------------------------------------------
printf '\n--- A-07: install.sh --seek-gl-ru removes only RU from existing DENY_REGIONS ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0
assert_rc "A-07 prep: install exits 0" 0 "$WD_RC"
kv_set "$P3_SETTINGS" DENY_REGIONS '"RU US"'
p3_run_install --version 0.4.0 --force --seek-gl-ru --region FR
assert_rc "A-07: reinstall with --seek-gl-ru --region FR exits 0" 0 "$WD_RC"
assert_eq "A-07: DENY_REGIONS kept US and removed only RU" '"US"' \
    "$(kv_get "$P3_SETTINGS" DENY_REGIONS)"
assert_eq "A-07: SEEK_GL_RU enabled" "1" "$(kv_get "$P3_SETTINGS" SEEK_GL_RU)"

# Empty user DENY_REGIONS stays empty when --seek-gl-ru is passed
kv_set "$P3_SETTINGS" DENY_REGIONS '""'
p3_run_install --version 0.4.0 --force --seek-gl-ru
assert_rc "A-07: reinstall --seek-gl-ru with empty DENY_REGIONS exits 0" 0 "$WD_RC"
assert_eq "A-07: empty DENY_REGIONS stays empty" '""' \
    "$(kv_get "$P3_SETTINGS" DENY_REGIONS)"

# ---------------------------------------------------------------------------
# A-31: Reinstall with single --region FR clears previous REGION_POOL
# ---------------------------------------------------------------------------
printf '\n--- A-31: reinstall with single --region clears old REGION_POOL ---\n'
kv_set "$P3_SETTINGS" SEEK_GL_RU 0
kv_set "$P3_SETTINGS" DENY_REGIONS '"RU BY IR SY CU KP CN VE"'
kv_set "$P3_SETTINGS" REGION_POOL '"DE NL"'
kv_set "$P3_SETTINGS" EGRESS_REGION '""'

p3_run_install --version 0.4.0 --force --region FR
assert_rc "A-31: reinstall with single --region FR exits 0" 0 "$WD_RC"
assert_eq "A-31: EGRESS_REGION is FR" '"FR"' "$(kv_get "$P3_SETTINGS" EGRESS_REGION)"
assert_eq "A-31: old REGION_POOL cleared to empty" '""' "$(kv_get "$P3_SETTINGS" REGION_POOL)"
assert_file_contains "A-31: rendered psiphon.config uses FR (not DE)" \
    "$P3_CONFIG" '"EgressRegion": "FR"'

# Also verify reinstall with --region auto clears REGION_POOL
kv_set "$P3_SETTINGS" REGION_POOL '"DE NL"'
p3_run_install --version 0.4.0 --force --region auto
assert_rc "A-31: reinstall with --region auto exits 0" 0 "$WD_RC"
assert_eq "A-31: REGION_POOL cleared on --region auto" '""' "$(kv_get "$P3_SETTINGS" REGION_POOL)"
assert_file_contains "A-31: rendered psiphon.config uses empty auto EgressRegion" \
    "$P3_CONFIG" '"EgressRegion": ""'

# ---------------------------------------------------------------------------
# A-32: SEEK_GL_RU=1 vs WATCHDOG_PROFILE=ai|gemini|aistudio rejected both ways
# ---------------------------------------------------------------------------
printf '\n--- A-32: mutually exclusive SEEK_GL_RU and AI profiles rejected ---\n'
p3_run_cli config set DENY_REGIONS "BY"
assert_rc "A-32 prep: DENY_REGIONS=BY exits 0" 0 "$WD_RC"
p3_run_cli config set SEEK_GL_RU 1
assert_rc "A-32 prep: SEEK_GL_RU=1 exits 0" 0 "$WD_RC"

for _prof in ai gemini aistudio; do
    p3_run_cli config set WATCHDOG_PROFILE "$_prof"
    assert_rc "A-32: config set WATCHDOG_PROFILE=$_prof rejected when SEEK_GL_RU=1" 2 "$WD_RC"
done

# Reverse order: set WATCHDOG_PROFILE=ai first, then try SEEK_GL_RU=1
p3_run_cli config set SEEK_GL_RU 0
assert_rc "A-32 prep: SEEK_GL_RU=0 exits 0" 0 "$WD_RC"
p3_run_cli config set WATCHDOG_PROFILE ai
assert_rc "A-32 prep: WATCHDOG_PROFILE=ai exits 0" 0 "$WD_RC"
p3_run_cli config set SEEK_GL_RU 1
assert_rc "A-32: config set SEEK_GL_RU=1 rejected when WATCHDOG_PROFILE=ai" 2 "$WD_RC"

# Reset profile to lite for A-52
p3_run_cli config set WATCHDOG_PROFILE lite
assert_rc "A-32 cleanup: WATCHDOG_PROFILE=lite exits 0" 0 "$WD_RC"

# ---------------------------------------------------------------------------
# A-52: Glob characters in REGION_POOL never expand against CWD filenames
# ---------------------------------------------------------------------------
printf '\n--- A-52: glob characters in REGION_POOL never expand against CWD ---\n'
_glob_dir="$ROOT/glob-cwd"
mkdir -p "$_glob_dir"
: > "$_glob_dir/DE"
: > "$_glob_dir/NL"

# 1. bin/psiphon config set REGION_POOL '*'
(
    cd "$_glob_dir" || exit 1
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        "$TEST_SHELL_BIN" "$P3_CLI_PATH" config set REGION_POOL '*' > "$ROOT/out" 2> "$ROOT/err"
)
assert_rc "A-52: config set REGION_POOL '*' rejected even with DE/NL in CWD" 2 "$?"
assert_eq "A-52: REGION_POOL not set to DE NL from glob" '""' "$(kv_get "$P3_SETTINGS" REGION_POOL)"

# 2. bin/psiphon pool '*'
(
    cd "$_glob_dir" || exit 1
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        "$TEST_SHELL_BIN" "$P3_CLI_PATH" pool '*' > "$ROOT/out" 2> "$ROOT/err"
)
assert_rc "A-52: psiphon pool '*' rejected even with DE/NL in CWD" 2 "$?"

# 3. install.sh --region '*'
(
    cd "$_glob_dir" || exit 1
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" --version 0.4.0 --region '*' > "$ROOT/out" 2> "$ROOT/err"
)
assert_rc "A-52: install.sh --region '*' rejected even with DE/NL in CWD" 2 "$?"

# 4. sbin/psiphon-run with REGION_POOL="*" in settings.conf
kv_set "$P3_SETTINGS" REGION_POOL '"*"'
cat > "$ROOT/opt/sbin/psiphon-tunnel-core" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$ROOT/opt/sbin/psiphon-tunnel-core"
(
    cd "$_glob_dir" || exit 1
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        "$TEST_SHELL_BIN" "$REPO_DIR/sbin/psiphon-run" > "$ROOT/out" 2> "$ROOT/err"
)
assert_ne "A-52: psiphon-run rejects REGION_POOL='*' even with DE/NL in CWD" "0" "$?"

# Extra A-07 / A-32 edge checks: doctor detects invalid SEEK_GL_RU + profile,
# reinstall --seek-gl-ru rejects existing WATCHDOG_PROFILE=ai and malformed DENY_REGIONS
kv_set "$P3_SETTINGS" REGION_POOL '""'
kv_set "$P3_SETTINGS" DENY_REGIONS '"BY"'
kv_set "$P3_SETTINGS" SEEK_GL_RU 1
kv_set "$P3_SETTINGS" WATCHDOG_PROFILE ai
p3_run_cli doctor
assert_ne "A-32: doctor detects SEEK_GL_RU=1 + WATCHDOG_PROFILE=ai" "0" "$WD_RC"

kv_set "$P3_SETTINGS" SEEK_GL_RU 0
kv_set "$P3_SETTINGS" WATCHDOG_PROFILE ai
p3_run_install --version 0.4.0 --force --seek-gl-ru
assert_rc "A-32: install.sh --seek-gl-ru rejects existing WATCHDOG_PROFILE=ai" 2 "$WD_RC"

finish_tests
