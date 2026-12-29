#!/bin/sh
# shellcheck disable=SC2016  # literal marker strings in awk/grep filters
# Synchronizes the embedded copy of lib/health.sh (helper-backed SOCKS5
# readiness check) across install.sh and bin/psiphon. Never edit the embedded
# block by hand.
#
# Usage:
#   sh tools/sync-health.sh           update all entrypoints
#   sh tools/sync-health.sh --check   verify all entrypoints are in sync

set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
REPO_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd) || exit 1

CHECK_ONLY=0
case "${1:-}" in
    '') ;;
    --check) CHECK_ONLY=1 ;;
    -h|--help)
        printf 'usage: %s [--check]\n' "$0"
        exit 0
        ;;
    *)
        printf 'sync-health.sh: unknown argument: %s\n' "$1" >&2
        exit 2
        ;;
esac

HEALTH_SRC="$REPO_DIR/lib/health.sh"
[ -r "$HEALTH_SRC" ] || { printf 'sync-health.sh: missing %s\n' "$HEALTH_SRC" >&2; exit 1; }

TMPBASE=${TMPDIR:-/tmp}
WORK=$(mktemp "$TMPBASE/psiphon-sync-health.XXXXXX") || exit 1
trap 'rm -f "$WORK" "$WORK.new"' 0

START_MARKER='# >>> psiphon-health (generated from lib/health.sh; run tools/sync-health.sh) >>>'
END_MARKER='# <<< psiphon-health <<<'

generate_block() {
    printf '%s\n' "$START_MARKER"
    printf '%s\n' '# Do not edit this block by hand. Canonical source is lib/health.sh.'
    awk 'NR == 1 && /^#!/ { next } { print }' "$HEALTH_SRC"
    printf '%s\n' "$END_MARKER"
}

generate_block > "$WORK" || exit 1

update_one() {
    _uo_file=$1
    [ -r "$_uo_file" ] || { printf 'sync-health.sh: missing %s\n' "$_uo_file" >&2; return 1; }
    if ! grep -Fqx "$START_MARKER" "$_uo_file" 2>/dev/null || \
       ! grep -Fqx "$END_MARKER" "$_uo_file" 2>/dev/null; then
        printf 'sync-health.sh: %s is missing psiphon-health markers\n' "$_uo_file" >&2
        return 1
    fi
    _uo_new="$WORK.new"
    HEALTH_BLOCK_FILE="$WORK" HEALTH_START="$START_MARKER" HEALTH_END="$END_MARKER" awk '
        BEGIN {
            blockfile = ENVIRON["HEALTH_BLOCK_FILE"]
            smark = ENVIRON["HEALTH_START"]
            emark = ENVIRON["HEALTH_END"]
            skip = 0
            done = 0
        }
        $0 == smark {
            if (!done) {
                while ((getline line < blockfile) > 0) print line
                close(blockfile)
                done = 1
            }
            skip = 1
            next
        }
        $0 == emark {
            if (skip) {
                skip = 0
                next
            }
        }
        skip { next }
        { print }
    ' "$_uo_file" > "$_uo_new" || return 1
    if [ "$CHECK_ONLY" = 1 ]; then
        if cmp -s "$_uo_file" "$_uo_new"; then
            return 0
        fi
        printf 'sync-health.sh: %s is out of sync; run sh tools/sync-health.sh\n' "$_uo_file" >&2
        return 1
    fi
    if cmp -s "$_uo_file" "$_uo_new"; then
        rm -f "$_uo_new"
        return 0
    fi
    cat "$_uo_new" > "$_uo_file" || return 1
    rm -f "$_uo_new"
    printf 'sync-health.sh: updated %s\n' "$_uo_file"
    return 0
}

rc=0
for _rel in \
    install.sh \
    bin/psiphon
do
    update_one "$REPO_DIR/$_rel" || rc=1
done
exit "$rc"
