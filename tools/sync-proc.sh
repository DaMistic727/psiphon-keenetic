#!/bin/sh
# shellcheck disable=SC2016  # literal marker strings in awk/grep filters
# Synchronizes the embedded copy of lib/proc.sh (proc_identity + cmd_matches_name)
# across all 7 entrypoints. Never edit the embedded block by hand.
#
# Usage:
#   sh tools/sync-proc.sh           update all 7 entrypoints
#   sh tools/sync-proc.sh --check   verify all 7 entrypoints are in sync (exit 1 if stale)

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
        printf 'sync-proc.sh: unknown argument: %s\n' "$1" >&2
        exit 2
        ;;
esac

PROC_SRC="$REPO_DIR/lib/proc.sh"
[ -r "$PROC_SRC" ] || { printf 'sync-proc.sh: missing %s\n' "$PROC_SRC" >&2; exit 1; }

TMPBASE=${TMPDIR:-/tmp}
WORK=$(mktemp "$TMPBASE/psiphon-sync-proc.XXXXXX") || exit 1
trap 'rm -f "$WORK" "$WORK.new"' 0

START_MARKER='# >>> psiphon-proc (generated from lib/proc.sh; run tools/sync-proc.sh) >>>'
END_MARKER='# <<< psiphon-proc <<<'

generate_block() {
    printf '%s\n' "$START_MARKER"
    printf '%s\n' '# Do not edit this block by hand. Canonical source is lib/proc.sh.'
    awk 'NR == 1 && /^#!/ { next } { print }' "$PROC_SRC"
    printf '%s\n' "$END_MARKER"
}

generate_block > "$WORK" || exit 1

update_one() {
    _uo_file=$1
    [ -r "$_uo_file" ] || { printf 'sync-proc.sh: missing %s\n' "$_uo_file" >&2; return 1; }
    if ! grep -Fqx "$START_MARKER" "$_uo_file" 2>/dev/null || \
       ! grep -Fqx "$END_MARKER" "$_uo_file" 2>/dev/null; then
        printf 'sync-proc.sh: %s is missing psiphon-proc markers\n' "$_uo_file" >&2
        return 1
    fi
    _uo_new="$WORK.new"
    PROC_BLOCK_FILE="$WORK" PROC_START="$START_MARKER" PROC_END="$END_MARKER" awk '
        BEGIN {
            blockfile = ENVIRON["PROC_BLOCK_FILE"]
            smark = ENVIRON["PROC_START"]
            emark = ENVIRON["PROC_END"]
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
        printf 'sync-proc.sh: %s is out of sync; run sh tools/sync-proc.sh\n' "$_uo_file" >&2
        return 1
    fi
    if cmp -s "$_uo_file" "$_uo_new"; then
        rm -f "$_uo_new"
        return 0
    fi
    cat "$_uo_new" > "$_uo_file" || return 1
    rm -f "$_uo_new"
    printf 'sync-proc.sh: updated %s\n' "$_uo_file"
    return 0
}

rc=0
for _rel in \
    bin/psiphon \
    etc/init.d/S99psiphon \
    install.sh \
    sbin/psiphon-supervisor \
    sbin/psiphon-watchdog \
    sbin/psiphon-watchdogd \
    uninstall.sh
do
    update_one "$REPO_DIR/$_rel" || rc=1
done
exit "$rc"
