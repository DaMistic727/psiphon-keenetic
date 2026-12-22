#!/bin/sh
# shellcheck disable=SC2016  # literal marker strings in awk/sed filters
# Synchronizes the embedded copy of lib/ui.sh + lib/i18n.sh in the standalone
# install.sh and uninstall.sh scripts. Never edit the embedded block by hand.
#
# Usage:
#   sh tools/sync-ui.sh           update both standalone scripts
#   sh tools/sync-ui.sh --check   verify both scripts are in sync (exit 1 if stale)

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
        printf 'sync-ui.sh: unknown argument: %s\n' "$1" >&2
        exit 2
        ;;
esac

UI_SRC="$REPO_DIR/lib/ui.sh"
I18N_SRC="$REPO_DIR/lib/i18n.sh"
[ -r "$UI_SRC" ] || { printf 'sync-ui.sh: missing %s\n' "$UI_SRC" >&2; exit 1; }
[ -r "$I18N_SRC" ] || { printf 'sync-ui.sh: missing %s\n' "$I18N_SRC" >&2; exit 1; }

TMPBASE=${TMPDIR:-/tmp}
WORK=$(mktemp "$TMPBASE/psiphon-sync-ui.XXXXXX") || exit 1
trap 'rm -f "$WORK" "$WORK.new"' 0

generate_block() {
    printf '%s\n' '# >>> psiphon-ui (generated from lib/ui.sh + lib/i18n.sh; run tools/sync-ui.sh) >>>'
    printf '%s\n' '# Do not edit this block by hand. Embedded for standalone install.sh /'
    printf '%s\n' '# uninstall.sh; canonical source is lib/ui.sh + lib/i18n.sh.'
    awk 'NR == 1 && /^#!/ { next } { print }' "$UI_SRC"
    printf '\n'
    awk 'NR == 1 && /^#!/ { next } { print }' "$I18N_SRC"
    printf '%s\n' '# <<< psiphon-ui <<<'
}

generate_block > "$WORK" || exit 1

update_one() {
    _uo_file=$1
    [ -r "$_uo_file" ] || { printf 'sync-ui.sh: missing %s\n' "$_uo_file" >&2; return 1; }
    _uo_new="$WORK.new"
    if grep -q '^# >>> psiphon-ui (generated from lib/ui.sh + lib/i18n.sh; run tools/sync-ui.sh) >>>$' "$_uo_file" 2>/dev/null; then
        UI_BLOCK_FILE="$WORK" awk '
            BEGIN { blockfile = ENVIRON["UI_BLOCK_FILE"]; skip = 0; done = 0 }
            /^# >>> psiphon-ui \(generated from lib\/ui\.sh \+ lib\/i18n\.sh; run tools\/sync-ui\.sh\) >>>$/ {
                if (!done) {
                    while ((getline line < blockfile) > 0) print line
                    close(blockfile)
                    done = 1
                }
                skip = 1
                next
            }
            /^# <<< psiphon-ui <<<$/ { if (skip) { skip = 0; next } }
            skip { next }
            { print }
        ' "$_uo_file" > "$_uo_new" || return 1
    else
        awk -v blockfile="$WORK" '
            BEGIN { inserted = 0; seen_shebang = 0; in_header = 1 }
            function insert_block(    line) {
                while ((getline line < blockfile) > 0) print line
                close(blockfile)
                inserted = 1
            }
            NR == 1 && /^#!/ {
                print
                seen_shebang = 1
                next
            }
            {
                line = $0
                if (!inserted) {
                    # Insert before the first non-comment, non-blank line after
                    # the leading header comment block.
                    if (line !~ /^#/ && line !~ /^[[:space:]]*$/) {
                        print ""
                        insert_block()
                    }
                }
                print
            }
            END {
                if (!inserted) insert_block()
            }
        ' "$_uo_file" > "$_uo_new" || return 1
    fi
    if [ "$CHECK_ONLY" = 1 ]; then
        if cmp -s "$_uo_file" "$_uo_new"; then
            return 0
        fi
        printf 'sync-ui.sh: %s is out of sync; run sh tools/sync-ui.sh\n' "$_uo_file" >&2
        return 1
    fi
    if cmp -s "$_uo_file" "$_uo_new"; then
        rm -f "$_uo_new"
        return 0
    fi
    # Preserve mode via cp to the original path after atomic-safe check.
    cat "$_uo_new" > "$_uo_file" || return 1
    rm -f "$_uo_new"
    printf 'sync-ui.sh: updated %s\n' "$_uo_file"
    return 0
}

rc=0
update_one "$REPO_DIR/install.sh" || rc=1
update_one "$REPO_DIR/uninstall.sh" || rc=1
exit "$rc"
