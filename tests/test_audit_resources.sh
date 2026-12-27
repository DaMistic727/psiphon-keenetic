#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2016  # intentional single-quoted sh -c subshell scripts
# Regression tests for Stage 18 audit findings:
# - A-64: instance create sums real GOMEMLIMIT values (and flags off/unknown) instead of fixed 64 MiB * N
# - A-65: supervisor & watchdog serialize rotate_logs with atomic symlink lock so .1 is never clobbered to 0 bytes
# - A-66: psiphon-run renders in tmpfs and skips rewriting /opt psiphon.config when content and permissions match

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

make_s18_env() {
    S18_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/s18.XXXXXX")
    S18_PREFIX="$S18_ROOT/opt"
    S18_RUN="$S18_ROOT/tmp/psiphon/run"
    S18_STATE="$S18_ROOT/tmp/psiphon/state"
    S18_LOG="$S18_ROOT/tmp/psiphon/log"
    mkdir -p "$S18_PREFIX/etc/psiphon" "$S18_PREFIX/sbin" "$S18_PREFIX/bin" \
             "$S18_PREFIX/var/lib/psiphon/data" "$S18_PREFIX/lib/psiphon/0.4.0/lib" \
             "$S18_RUN" "$S18_STATE" "$S18_LOG"
    cp "$REPO_DIR/etc/psiphon/settings.conf" "$S18_PREFIX/etc/psiphon/settings.conf"
    cp "$REPO_DIR/etc/psiphon/psiphon.config.in" "$S18_PREFIX/etc/psiphon/psiphon.config.in"
    cp "$REPO_DIR/sbin/psiphon-run" "$S18_PREFIX/sbin/psiphon-run"
    cp "$REPO_DIR/sbin/psiphon-supervisor" "$S18_PREFIX/sbin/psiphon-supervisor"
    cp "$REPO_DIR/sbin/psiphon-watchdog" "$S18_PREFIX/sbin/psiphon-watchdog"
    cp "$REPO_DIR/bin/psiphon" "$S18_PREFIX/bin/psiphon"
    cp "$REPO_DIR/lib/"*.sh "$S18_PREFIX/lib/psiphon/0.4.0/lib/"
    printf '0.4.0\n' > "$S18_PREFIX/lib/psiphon/current"
    cat > "$S18_PREFIX/sbin/psiphon-tunnel-core" <<'EOF'
#!/bin/sh
exit 0
EOF
    chmod 755 "$S18_PREFIX/sbin/"* "$S18_PREFIX/bin/psiphon"
    cat > "$S18_ROOT/net_tcp" <<'EOF'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
EOF
    cat > "$S18_ROOT/net_tcp6" <<'EOF'
  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
EOF
    PSIPHON_NET_TCP_FILE="$S18_ROOT/net_tcp"
    PSIPHON_NET_TCP6_FILE="$S18_ROOT/net_tcp6"
    export PSIPHON_NET_TCP_FILE PSIPHON_NET_TCP6_FILE
}

s18_set() {
    _k=$1
    _v=$2
    awk -v k="$_k" -v v="$_v" '
        index($0, k "=") == 1 { print k "=" v; found = 1; next }
        { print }
        END { if (!found) print k "=" v }
    ' "$S18_PREFIX/etc/psiphon/settings.conf" > "$S18_PREFIX/etc/psiphon/settings.conf.tmp"
    mv -f "$S18_PREFIX/etc/psiphon/settings.conf.tmp" "$S18_PREFIX/etc/psiphon/settings.conf"
}

# ---------------------------------------------------------------------------
# A-64: instance create sums real GOMEMLIMIT values (and flags off/unknown)
# ---------------------------------------------------------------------------
printf '\n--- A-64: honest GOMEMLIMIT memory estimate in instance create ---\n'
make_s18_env
printf 'MemTotal:       262144 kB\n' > "$S18_ROOT/meminfo"

# Case 1: default=192MiB + new=64MiB = 256MiB > 75% of 256MiB -> MUST warn
# (Old fixed 64MiB * 2 = 128MiB <= 192MiB falsely stayed silent!)
s18_set GOMEMLIMIT '"192MiB"'
PSIPHON_ROOT="$S18_ROOT" PSIPHON_TEST_AS_ROOT=1 PSIPHON_MEMINFO_FILE="$S18_ROOT/meminfo" \
    "$TEST_SHELL_BIN" "$S18_PREFIX/bin/psiphon" instance create ai1 --socks-port 10821 --gomemlimit 64MiB \
    >"$S18_ROOT/a64_1.out" 2>"$S18_ROOT/a64_1.err"
assert_rc "A-64 case1: instance create succeeds" 0 "$?"
assert_contains "A-64 case1: warns when actual GOMEMLIMIT sum exceeds 75% RAM" \
    "$(cat "$S18_ROOT/a64_1.err")" "warning:"
assert_contains "A-64 case1: warning cites configured Go soft limits" \
    "$(cat "$S18_ROOT/a64_1.err")" "262144 KiB"

# Case 2: default=off on 1 GiB RAM -> MUST warn because off is unbounded!
printf 'MemTotal:       1048576 kB\n' > "$S18_ROOT/meminfo"
s18_set GOMEMLIMIT '"off"'
PSIPHON_ROOT="$S18_ROOT" PSIPHON_TEST_AS_ROOT=1 PSIPHON_MEMINFO_FILE="$S18_ROOT/meminfo" \
    "$TEST_SHELL_BIN" "$S18_PREFIX/bin/psiphon" instance create ai2 --socks-port 10822 --gomemlimit 32MiB \
    >"$S18_ROOT/a64_2.out" 2>"$S18_ROOT/a64_2.err"
assert_rc "A-64 case2: instance create succeeds" 0 "$?"
assert_contains "A-64 case2: warns when any instance has GOMEMLIMIT=off" \
    "$(cat "$S18_ROOT/a64_2.err")" "off=1"

# Case 3: default=32MiB + new=32MiB on 256 MiB RAM (remove ai1/ai2 first) -> 64 MiB <= 192 MiB -> NO warning
rm -rf "$S18_PREFIX/etc/psiphon/instances"
printf 'MemTotal:       262144 kB\n' > "$S18_ROOT/meminfo"
s18_set GOMEMLIMIT '"32MiB"'
PSIPHON_ROOT="$S18_ROOT" PSIPHON_TEST_AS_ROOT=1 PSIPHON_MEMINFO_FILE="$S18_ROOT/meminfo" \
    "$TEST_SHELL_BIN" "$S18_PREFIX/bin/psiphon" instance create ai3 --socks-port 10823 --gomemlimit 32MiB \
    >"$S18_ROOT/a64_3.out" 2>"$S18_ROOT/a64_3.err"
assert_rc "A-64 case3: instance create succeeds" 0 "$?"
assert_eq "A-64 case3: no warning when real sum (64 MiB) is well under 75% of 256 MiB" \
    "" "$(cat "$S18_ROOT/a64_3.err")"
rm -rf "$S18_ROOT"

# ---------------------------------------------------------------------------
# A-65: concurrent rotate_logs between supervisor & watchdog never clobbers .1
# ---------------------------------------------------------------------------
printf '\n--- A-65: concurrent log rotation serialization ---\n'
make_s18_env
# Extract rotate_logs + helpers from both supervisor and watchdog into runnable harnesses
# with a deterministic barrier on `tail` in process A.
S18_BARRIER_DIR="$S18_ROOT/barrier"
S18_BARRIER_BIN="$S18_ROOT/barrierbin"
mkdir -p "$S18_BARRIER_DIR" "$S18_BARRIER_BIN"
cat > "$S18_BARRIER_BIN/tail" <<'EOF'
#!/bin/sh
if [ -n "${S18_WAIT_BARRIER:-}" ]; then
    : > "$S18_BARRIER_DIR/in_tail"
    _i=0
    while [ ! -f "$S18_BARRIER_DIR/release" ] && [ "$_i" -lt 100 ]; do
        sleep 0.05 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
fi
exec /usr/bin/tail "$@"
EOF
# Locate real tail dynamically so it works on both macOS (/usr/bin/tail) and Alpine (/usr/bin/tail or /bin/tail)
_real_tail="$(command -v tail)"
sed "s|/usr/bin/tail|$_real_tail|g" "$S18_BARRIER_BIN/tail" > "$S18_BARRIER_BIN/tail.new"
mv -f "$S18_BARRIER_BIN/tail.new" "$S18_BARRIER_BIN/tail"
chmod 755 "$S18_BARRIER_BIN/tail"

# Write a 2048-byte client.log (exceeds LOG_MAX_KB=1 = 1024B, keep LOG_KEEP_KB=1 = 1024B)
awk 'BEGIN { for (i = 0; i < 64; i++) printf "0123456789abcdef0123456789abcde\n" }' > "$S18_LOG/client.log"
: > "$S18_LOG/supervisor.log"
: > "$S18_LOG/watchdog.log"

# Build helper scripts that load only the functions of supervisor and watchdog
awk '/^trap / { exit } { print }' "$S18_PREFIX/sbin/psiphon-supervisor" > "$S18_ROOT/sup_fn.sh"
awk '/^case "\$\{1:-\}" in/ { exit } { print }' "$S18_PREFIX/sbin/psiphon-watchdog" > "$S18_ROOT/wd_fn.sh"

# Process A (watchdog) enters rotate_logs and pauses inside tail
S18_BARRIER_DIR="$S18_BARRIER_DIR" S18_WAIT_BARRIER=1 PATH="$S18_BARRIER_BIN:$PATH" \
    PSIPHON_ROOT="$S18_ROOT" "$TEST_SHELL_BIN" -c '
        _fn=$1; shift
        . "$_fn"
        LOG_MAX_KB=1
        LOG_KEEP_KB=1
        rotate_logs
    ' sh "$S18_ROOT/wd_fn.sh" &
_pa=$!
wait_for_file "$S18_BARRIER_DIR/in_tail" 40 || true

# While A is mid-rotation, Process B (supervisor) runs rotate_logs!
PSIPHON_ROOT="$S18_ROOT" "$TEST_SHELL_BIN" -c '
    _fn=$1; shift
    . "$_fn"
    LOG_MAX_KB=1
    LOG_KEEP_KB=1
    rotate_logs
' sh "$S18_ROOT/sup_fn.sh" &
_pb=$!
sleep 0.2 2>/dev/null || sleep 1
: > "$S18_BARRIER_DIR/release"
wait "$_pa" 2>/dev/null || true
wait "$_pb" 2>/dev/null || true

_sz_prev="$(wc -c < "$S18_LOG/client.log.1" 2>/dev/null | tr -d ' \t\r\n')"
_sz_cur="$(wc -c < "$S18_LOG/client.log" 2>/dev/null | tr -d ' \t\r\n')"
assert_eq "A-65: client.log.1 keeps full 1024-byte tail (not clobbered to 0)" "1024" "$_sz_prev"
assert_eq "A-65: active client.log truncated to 0" "0" "$_sz_cur"
if [ -L "$S18_LOG/.rotate.lock" ] || [ -e "$S18_LOG/.rotate.lock" ]; then
    fail "A-65: rotation lock removed after rotate_logs completes"
else
    pass "A-65: rotation lock removed after rotate_logs completes"
fi

# Stale rotation lock recovery (dead PID)
ln -s "999999:linux:1" "$S18_LOG/.rotate.lock"
awk 'BEGIN { for (i = 0; i < 64; i++) printf "fedcba9876543210fedcba987654321\n" }' > "$S18_LOG/client.log"
PSIPHON_ROOT="$S18_ROOT" "$TEST_SHELL_BIN" -c '
    . "$1"
    LOG_MAX_KB=1
    LOG_KEEP_KB=1
    rotate_logs
' sh "$S18_ROOT/sup_fn.sh"
_sz_prev2="$(wc -c < "$S18_LOG/client.log.1" 2>/dev/null | tr -d ' \t\r\n')"
assert_eq "A-65 stale lock: stale lock cleared and client.log rotated" "1024" "$_sz_prev2"
assert_contains "A-65 stale lock: client.log.1 has new content" "$(head -n 1 "$S18_LOG/client.log.1")" "fedcba9876543210"
rm -rf "$S18_ROOT"

# ---------------------------------------------------------------------------
# A-66: psiphon-run skips rewriting identical psiphon.config on /opt
# ---------------------------------------------------------------------------
printf '\n--- A-66: psiphon-run avoids rewriting identical psiphon.config ---\n'
make_s18_env
PSIPHON_ROOT="$S18_ROOT" "$TEST_SHELL_BIN" "$S18_PREFIX/sbin/psiphon-run" \
    >"$S18_ROOT/a66_1.out" 2>"$S18_ROOT/a66_1.err"
assert_rc "A-66: first psiphon-run exits 0" 0 "$?"
assert_file_exists "A-66: psiphon.config created" "$S18_PREFIX/etc/psiphon/psiphon.config"

# Record inode + stamp old mtime so we detect ANY replacement or write!
touch -t 202001010000 "$S18_PREFIX/etc/psiphon/psiphon.config"
_ino1="$(stat -c '%i' "$S18_PREFIX/etc/psiphon/psiphon.config" 2>/dev/null || stat -f '%i' "$S18_PREFIX/etc/psiphon/psiphon.config")"
_mt1="$(stat -c '%Y' "$S18_PREFIX/etc/psiphon/psiphon.config" 2>/dev/null || stat -f '%m' "$S18_PREFIX/etc/psiphon/psiphon.config")"

PSIPHON_ROOT="$S18_ROOT" "$TEST_SHELL_BIN" "$S18_PREFIX/sbin/psiphon-run" \
    >"$S18_ROOT/a66_2.out" 2>"$S18_ROOT/a66_2.err"
assert_rc "A-66: second identical psiphon-run exits 0" 0 "$?"
_ino2="$(stat -c '%i' "$S18_PREFIX/etc/psiphon/psiphon.config" 2>/dev/null || stat -f '%i' "$S18_PREFIX/etc/psiphon/psiphon.config")"
_mt2="$(stat -c '%Y' "$S18_PREFIX/etc/psiphon/psiphon.config" 2>/dev/null || stat -f '%m' "$S18_PREFIX/etc/psiphon/psiphon.config")"
assert_eq "A-66: identical config keeps same inode (no rewrite on /opt)" "$_ino1" "$_ino2"
assert_eq "A-66: identical config keeps same mtime (no rewrite on /opt)" "$_mt1" "$_mt2"

# Changing SOCKS_PORT updates psiphon.config with mode 600
s18_set SOCKS_PORT 10899
PSIPHON_ROOT="$S18_ROOT" "$TEST_SHELL_BIN" "$S18_PREFIX/sbin/psiphon-run" \
    >"$S18_ROOT/a66_3.out" 2>"$S18_ROOT/a66_3.err"
assert_rc "A-66: changed settings psiphon-run exits 0" 0 "$?"
assert_file_contains "A-66: changed SOCKS_PORT rendered into psiphon.config" \
    "$S18_PREFIX/etc/psiphon/psiphon.config" "10899"
_mode="$(stat -c '%a' "$S18_PREFIX/etc/psiphon/psiphon.config" 2>/dev/null || stat -f '%Lp' "$S18_PREFIX/etc/psiphon/psiphon.config")"
assert_eq "A-66: psiphon.config has mode 600" "600" "$_mode"

# Symlink at psiphon.config path must be rejected (never follow symlink)
rm -f "$S18_PREFIX/etc/psiphon/psiphon.config"
printf 'keep-me\n' > "$S18_ROOT/target"
ln -s "$S18_ROOT/target" "$S18_PREFIX/etc/psiphon/psiphon.config"
PSIPHON_ROOT="$S18_ROOT" "$TEST_SHELL_BIN" "$S18_PREFIX/sbin/psiphon-run" \
    >"$S18_ROOT/a66_4.out" 2>"$S18_ROOT/a66_4.err"
assert_rc "A-66: refuses symlink at psiphon.config" 1 "$?"
assert_eq "A-66: symlink target untouched" "keep-me" "$(cat "$S18_ROOT/target")"

# A-66 (targeted): failed chmod on staged USB temp file fails closed, preserves existing config, leaves no .tmp
rm -f "$S18_PREFIX/etc/psiphon/psiphon.config"
s18_set SOCKS_PORT 10810
PSIPHON_ROOT="$S18_ROOT" "$TEST_SHELL_BIN" "$S18_PREFIX/sbin/psiphon-run" \
    >"$S18_ROOT/a66_5.out" 2>"$S18_ROOT/a66_5.err"
assert_rc "A-66 (targeted) prep: baseline psiphon.config created" 0 "$?"
cp "$S18_PREFIX/etc/psiphon/psiphon.config" "$S18_ROOT/cfg.orig"
_ino_orig="$(stat -c '%i' "$S18_PREFIX/etc/psiphon/psiphon.config" 2>/dev/null || stat -f '%i' "$S18_PREFIX/etc/psiphon/psiphon.config")"

# Inject a mock chmod that fails ONLY on .psiphon.config.tmp.*
_a66_mbin="$S18_ROOT/mbin"
mkdir -p "$_a66_mbin"
_real_chmod="$(command -v chmod)"
cat > "$_a66_mbin/chmod" <<EOF
#!/bin/sh
for _a in "\$@"; do
    case "\$_a" in
        *.psiphon.config.tmp.*) exit 1 ;;
    esac
done
exec "$_real_chmod" "\$@"
EOF
chmod 755 "$_a66_mbin/chmod"

s18_set SOCKS_PORT 10888
PATH="$_a66_mbin:$PATH" PSIPHON_ROOT="$S18_ROOT" "$TEST_SHELL_BIN" "$S18_PREFIX/sbin/psiphon-run" \
    >"$S18_ROOT/a66_6.out" 2>"$S18_ROOT/a66_6.err"
assert_ne "A-66 (targeted): chmod failure on staged config aborts publish" "0" "$?"
assert_files_equal "A-66 (targeted): existing psiphon.config preserved byte-for-byte on staging error" \
    "$S18_ROOT/cfg.orig" "$S18_PREFIX/etc/psiphon/psiphon.config"
_ino_after="$(stat -c '%i' "$S18_PREFIX/etc/psiphon/psiphon.config" 2>/dev/null || stat -f '%i' "$S18_PREFIX/etc/psiphon/psiphon.config")"
assert_eq "A-66 (targeted): existing psiphon.config inode untouched on staging error" "$_ino_orig" "$_ino_after"
_leftover_tmp="$(find "$S18_PREFIX/etc/psiphon" -name '.psiphon.config.tmp.*' 2>/dev/null)"
assert_eq "A-66 (targeted): no .psiphon.config.tmp.* left behind after staging failure" "" "$_leftover_tmp"
rm -rf "$S18_ROOT"

finish_tests
