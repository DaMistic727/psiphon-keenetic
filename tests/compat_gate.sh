#!/bin/sh
# Keenetic/Netcraze stock-BusyBox compatibility gate.
#
# Static guard against reintroducing desktop/GNU-only commands or options that
# are known to be absent/unsupported on Keenetic BusyBox 1.38:
#   - nc(1) only supports "nc IPADDR PORT" (no -w/-i/-e/... options)
#   - timeout(1) is not installed at all
#   - od(1) supports only legacy formats (-b here); no -A/-t/-j/-N
#   - no GNU coreutils extensions (readlink -f, realpath, sed -i, ...),
#     no flock/pgrep/pidof, no desktop find/xargs extensions
#   - SOCKS5 readiness must go through the psiphon-probe helper contract
#     (socks5-check-v1), never through nc/od/dd/timeout/log-only checks.
#
# Usage: sh tests/compat_gate.sh [--repo REPO_DIR]

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
if [ "${1:-}" = "--repo" ] && [ -n "${2:-}" ]; then
    REPO_DIR=$2
fi

FILES="install.sh uninstall.sh bin/psiphon etc/init.d/S99psiphon lib/*.sh sbin/* scripts/*.sh tools/*.sh"
TMPBASE=${TMPDIR:-/tmp}
WORKDIR=$(mktemp -d "$TMPBASE/psiphon-compat-gate.XXXXXX")
trap 'rm -rf "$WORKDIR"' 0

fail=0
fail_msg() {
    printf 'compat_gate: FAIL: %s\n' "$*" >&2
    fail=1
}

# Produce comment-stripped production sources for pattern checks.
: > "$WORKDIR/code.txt"
for _rel in $FILES; do
    case "$_rel" in
        lib/health.sh) ;; # list documented utility names in its contract comment
    esac
    _path="$REPO_DIR/$_rel"
    [ -f "$_path" ] || continue
    case "$_path" in
        */tests/*) continue ;;
    esac
    awk -v f="$_rel" '
        /^[[:space:]]*#/ { next }
        {
            # Strip simple trailing comments only when the # is preceded by
            # whitespace and not inside a quoted string (conservative).
            print f ":" FNR ":" $0
        }
    ' "$_path" >> "$WORKDIR/code.txt"
done

check_absent() {
    _desc=$1
    _pat=$2
    if grep -E -e "$_pat" "$WORKDIR/code.txt" > "$WORKDIR/hits" 2>/dev/null; then
        _sample=$(head -n 3 "$WORKDIR/hits" | tr '\n' ' ')
        fail_msg "$_desc ($_sample)"
    fi
}

# nc must never be invoked, especially with options.
check_absent "nc invocation/options are forbidden in production" \
    '(^|[^A-Za-z0-9_.-])nc[[:space:]]+(-[^[:space:]]+|[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+|127\.0\.0\.1|\$|")'

# timeout binary must never be used (curl --timeout flags are not matched
# because they contain a leading --).
check_absent "external timeout(1) is forbidden in production" \
    '(^|[;&|[:space:]])timeout[[:space:]]+(-[^[:space:]]+|[0-9]+[[:space:]]+)'
check_absent "command -v timeout probing is forbidden in production" \
    'command[[:space:]]+-v[[:space:]]+timeout([^A-Za-z0-9_-]|$)'

# GNU od options are unsupported by Keenetic BusyBox.
check_absent "GNU od options (-A/-t/-j/-N) are forbidden" \
    '(^|[^A-Za-z0-9_])od[[:space:]]+(-[A-Za-z]*[AtjN]|--[a-z])'

# GNU/desktop-only utilities/options.
check_absent "GNU grep extensions are forbidden" \
    'grep[[:space:]]+(-[A-Za-z]*[PrRo]|--[a-z])'
check_absent "sed -i/-r/--in-place is forbidden" \
    'sed[[:space:]]+(-[inrE]*i|-[A-Za-z]*r|--in-place)'
check_absent "readlink -f/-e/-m is forbidden" \
    'readlink[[:space:]]+-[A-Za-z]*[femn]'
check_absent "realpath is forbidden" \
    '(^|[^A-Za-z0-9_])realpath[[:space:]]'
check_absent "flock is forbidden" \
    '(^|[^A-Za-z0-9_])flock([^A-Za-z0-9_]|$)'
check_absent "pgrep/pidof are forbidden" \
    '(^|[^A-Za-z0-9_])(pgrep|pidof)([^A-Za-z0-9_]|$)'
check_absent "desktop net-tools ss/netstat are forbidden" \
    '(^|[^A-Za-z0-9_])(ss|netstat)[[:space:]]+-'
check_absent "xargs -r/--no-run-if-empty is forbidden" \
    'xargs[[:space:]]+(-[A-Za-z]*r|--no-run-if-empty)'
check_absent "find -printf is forbidden" \
    'find[[:space:]].*-printf'

# SOCKS5 readiness must use the helper, never an opt-in bypass.
check_absent "legacy PSIPHON_VERIFY_SOCKS5_HANDSHAKE skip hook is forbidden" \
    'PSIPHON_VERIFY_SOCKS5_HANDSHAKE'
if ! grep -F -q 'socks5-check-v1' "$REPO_DIR/lib/health.sh"; then
    fail_msg "lib/health.sh does not require operations capability socks5-check-v1"
fi
if ! grep -F -q 'health_socks5_check' "$REPO_DIR/install.sh" || \
   ! grep -F -q 'health_socks5_check' "$REPO_DIR/bin/psiphon"; then
    fail_msg "install.sh and bin/psiphon must use health_socks5_check"
fi
if ! grep -F -q 'PSIPHON_PROBE_SHA256' "$REPO_DIR/install.sh"; then
    fail_msg "install.sh must verify staged psiphon-probe integrity via manifest"
fi

if [ "$fail" -ne 0 ]; then
    exit 1
fi
printf 'compat_gate: PASS (no forbidden GNU/desktop/external health-check commands)\n'
