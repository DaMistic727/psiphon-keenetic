#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Regression tests for Stage 10 audit findings:
# - A-12: instance create rejects SOCKS/HTTP ports occupied by an external listener (and unknown table)
# - A-13: config set rejects SOCKS_PORT/HTTP_PORT/HTTP_ENABLED colliding with another instance or listener
# - A-15: psiphon-supervisor wipe_datastore clears named instance datastore (and rejects symlink parents)
# - A-18: REGION_POOL completely excluded by DENY_REGIONS rejected in instance create, install, and psiphon-run
# - A-19: stale active_region=__AUTO__ ignored by psiphon-run when REGION_POOL_FALLBACK_AUTO=0

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

# ---------------------------------------------------------------------------
# Baseline install
# ---------------------------------------------------------------------------
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0 --no-watchdog
assert_rc "Stage 10 prep: install 0.4.0 exits 0" 0 "$WD_RC"
p3_stop_service

# ---------------------------------------------------------------------------
# A-12: instance create checks external listeners via doctor_port_state
# ---------------------------------------------------------------------------
printf '\n--- A-12: instance create detects occupied external listener ---\n'

# Simulate an external listener on 127.0.0.1:10820 (0x2A44) and 0.0.0.0:18082 (0x46A2)
cat > "$ROOT/net_tcp" <<'EOF'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 0100007F:2A44 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345
   1: 00000000:46A2 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12346
EOF

p3_run_cli instance create ext1 --socks-port 10820
assert_ne "A-12: instance create rejects occupied external SOCKS port 10820" "0" "$WD_RC"
assert_file_absent "A-12: ext1 not created on SOCKS port conflict" \
    "$P3_PREFIX/etc/psiphon/instances/ext1"

p3_run_cli instance create ext2 --socks-port 10821 --http-port 18082
assert_ne "A-12: instance create rejects occupied wildcard HTTP port 18082" "0" "$WD_RC"
assert_file_absent "A-12: ext2 not created on HTTP port conflict" \
    "$P3_PREFIX/etc/psiphon/instances/ext2"

# Unreadable /proc/net/tcp (unknown state) must fail closed in instance create
_saved_tcp="$PSIPHON_NET_TCP_FILE"
PSIPHON_NET_TCP_FILE="$ROOT/nonexistent_tcp"
export PSIPHON_NET_TCP_FILE
p3_run_cli instance create ext3 --socks-port 10822
assert_ne "A-12: instance create refuses when port state is unknown" "0" "$WD_RC"
assert_file_absent "A-12: ext3 not created when port state is unknown" \
    "$P3_PREFIX/etc/psiphon/instances/ext3"
PSIPHON_NET_TCP_FILE="$_saved_tcp"
export PSIPHON_NET_TCP_FILE

# Free port succeeds
p3_run_cli instance create alpha --socks-port 10830 --http-port 18083 --region DE
assert_rc "A-12: instance create succeeds on free ports 10830/18083" 0 "$WD_RC"

# ---------------------------------------------------------------------------
# A-13: config set rejects port collisions with other instances and external listeners
# ---------------------------------------------------------------------------
printf '\n--- A-13: config set rejects cross-instance and external port conflicts ---\n'

# Try changing alpha's SOCKS_PORT to default's 10810 -> MUST FAIL
p3_run_cli -i alpha config set SOCKS_PORT 10810
assert_ne "A-13: config set rejects SOCKS_PORT colliding with default (10810)" "0" "$WD_RC"
assert_eq "A-13: alpha SOCKS_PORT unchanged (10830)" "10830" \
    "$(kv_get "$P3_PREFIX/etc/psiphon/instances/alpha/settings.conf" SOCKS_PORT)"

# Try changing default's SOCKS_PORT to alpha's 10830 -> MUST FAIL
p3_run_cli config set SOCKS_PORT 10830
assert_ne "A-13: config set rejects default SOCKS_PORT colliding with alpha (10830)" "0" "$WD_RC"
assert_eq "A-13: default SOCKS_PORT unchanged (10810)" "10810" \
    "$(kv_get "$P3_SETTINGS" SOCKS_PORT)"

# Try setting default HTTP_PORT to alpha's active HTTP_PORT 18083 + enabling HTTP_ENABLED -> MUST FAIL
p3_run_cli config set HTTP_PORT 18083
# Even if HTTP_ENABLED=0 allowed storing HTTP_PORT, enabling HTTP_ENABLED=1 MUST fail!
p3_run_cli config set HTTP_ENABLED 1
assert_ne "A-13: enabling HTTP_ENABLED=1 rejects collision with alpha HTTP_PORT 18083" "0" "$WD_RC"
assert_eq "A-13: default HTTP_ENABLED remains 0" "0" "$(kv_get "$P3_SETTINGS" HTTP_ENABLED)"

# Try setting alpha SOCKS_PORT to externally occupied port 10820 -> MUST FAIL
p3_run_cli -i alpha config set SOCKS_PORT 10820
assert_ne "A-13: config set rejects externally occupied SOCKS_PORT 10820" "0" "$WD_RC"
assert_eq "A-13: alpha SOCKS_PORT remains 10830" "10830" \
    "$(kv_get "$P3_PREFIX/etc/psiphon/instances/alpha/settings.conf" SOCKS_PORT)"

# Setting alpha SOCKS_PORT to a genuinely free port 10831 succeeds
p3_run_cli -i alpha config set SOCKS_PORT 10831
assert_rc "A-13: config set accepts free SOCKS_PORT 10831" 0 "$WD_RC"
assert_eq "A-13: alpha SOCKS_PORT updated to 10831" "10831" \
    "$(kv_get "$P3_PREFIX/etc/psiphon/instances/alpha/settings.conf" SOCKS_PORT)"

# Reset net_tcp to empty
printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n' > "$ROOT/net_tcp"

# ---------------------------------------------------------------------------
# A-15: named instance rotation clears its datastore without touching default
# ---------------------------------------------------------------------------
printf '\n--- A-15: named instance rotate clears its datastore and preserves default ---\n'
printf 'default-sentinel\n' > "$P3_DATA_DIR/sentinel.txt"
printf 'alpha-sentinel\n' > "$P3_PREFIX/var/lib/psiphon/instances/alpha/data/sentinel.txt"

p3_run_cli -i alpha start
assert_rc "A-15 prep: start alpha exits 0" 0 "$WD_RC"
_alpha_gen1=$(cat "$ROOT/tmp/psiphon/instances/alpha/run/generation" 2>/dev/null || echo "")

p3_run_cli -i alpha rotate
assert_rc "A-15: psiphon -i alpha rotate exits 0" 0 "$WD_RC"
sleep 2
_alpha_gen2=$(cat "$ROOT/tmp/psiphon/instances/alpha/run/generation" 2>/dev/null || echo "")
assert_ne "A-15: alpha generation advanced on rotate" "$_alpha_gen1" "$_alpha_gen2"
assert_file_absent "A-15: alpha datastore sentinel was wiped by rotate" \
    "$P3_PREFIX/var/lib/psiphon/instances/alpha/data/sentinel.txt"
assert_file_exists "A-15: default datastore sentinel was NOT touched by alpha rotate" \
    "$P3_DATA_DIR/sentinel.txt"
assert_not_contains "A-15: supervisor.log has no refusing-to-wipe error" \
    "$(cat "$ROOT/tmp/psiphon/instances/alpha/log/supervisor.log" 2>/dev/null)" \
    "refusing to wipe unexpected data path"

p3_run_cli -i alpha stop
assert_rc "A-15 cleanup: stop alpha exits 0" 0 "$WD_RC"

# ---------------------------------------------------------------------------
# A-18 & A-19: psiphon-run rejects fully denied pool and respects FALLBACK_AUTO=0
# ---------------------------------------------------------------------------
printf '\n--- A-18 & A-19: psiphon-run denied pool rejection and __AUTO__ guard ---\n'
_run_root=$(mktemp -d "${TMPDIR:-/tmp}/a1819.XXXXXX")
mkdir -p "$_run_root/opt/etc/psiphon" "$_run_root/opt/sbin" \
         "$_run_root/opt/var/lib/psiphon/data" "$_run_root/tmp/psiphon/state"
cp "$REPO_DIR/etc/psiphon/settings.conf" "$_run_root/opt/etc/psiphon/settings.conf"
cp "$REPO_DIR/etc/psiphon/psiphon.config.in" "$_run_root/opt/etc/psiphon/psiphon.config.in"
cat > "$_run_root/opt/sbin/psiphon-tunnel-core" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$_run_root/opt/sbin/psiphon-tunnel-core"

# A-18: REGION_POOL="RU BY" with default DENY_REGIONS="RU BY ..." must fail in psiphon-run
cat > "$_run_root/opt/etc/psiphon/settings.conf" <<'EOF'
EGRESS_REGION=""
REGION_POOL="RU BY"
DENY_REGIONS="RU BY IR SY CU KP CN VE"
REGION_POOL_FALLBACK_AUTO=0
SOCKS_PORT=10810
HTTP_ENABLED=0
HTTP_PORT=8080
EOF
PSIPHON_ROOT="$_run_root" "$TEST_SHELL_BIN" "$REPO_DIR/sbin/psiphon-run" \
    >"$_run_root/a18.out" 2>"$_run_root/a18.err"
assert_ne "A-18: psiphon-run rejects REGION_POOL completely excluded by DENY_REGIONS" "0" "$?"
assert_contains "A-18: error explains no allowed country" \
    "$(cat "$_run_root/a18.err")" "no allowed country"

# A-19: stale active_region=__AUTO__ with REGION_POOL="DE NL" and REGION_POOL_FALLBACK_AUTO=0
cat > "$_run_root/opt/etc/psiphon/settings.conf" <<'EOF'
EGRESS_REGION=""
REGION_POOL="DE NL"
DENY_REGIONS="RU BY IR SY CU KP CN VE"
REGION_POOL_FALLBACK_AUTO=0
SOCKS_PORT=10810
HTTP_ENABLED=0
HTTP_PORT=8080
EOF
printf 'active_region=__AUTO__\n' > "$_run_root/tmp/psiphon/state/region.state"
PSIPHON_ROOT="$_run_root" "$TEST_SHELL_BIN" "$REPO_DIR/sbin/psiphon-run" \
    >"$_run_root/a19a.out" 2>"$_run_root/a19a.err"
assert_rc "A-19 (fallback=0): psiphon-run exits 0" 0 "$?"
assert_file_contains "A-19 (fallback=0): EgressRegion is DE (not empty auto)" \
    "$_run_root/opt/etc/psiphon/psiphon.config" '"EgressRegion": "DE"'

# When REGION_POOL_FALLBACK_AUTO=1, active_region=__AUTO__ IS honored
cat > "$_run_root/opt/etc/psiphon/settings.conf" <<'EOF'
EGRESS_REGION=""
REGION_POOL="DE NL"
DENY_REGIONS="RU BY IR SY CU KP CN VE"
REGION_POOL_FALLBACK_AUTO=1
SOCKS_PORT=10810
HTTP_ENABLED=0
HTTP_PORT=8080
EOF
PSIPHON_ROOT="$_run_root" "$TEST_SHELL_BIN" "$REPO_DIR/sbin/psiphon-run" \
    >"$_run_root/a19b.out" 2>"$_run_root/a19b.err"
assert_rc "A-19 (fallback=1): psiphon-run exits 0" 0 "$?"
assert_file_contains "A-19 (fallback=1): EgressRegion is empty auto" \
    "$_run_root/opt/etc/psiphon/psiphon.config" '"EgressRegion": ""'

rm -rf "$_run_root"
finish_tests
