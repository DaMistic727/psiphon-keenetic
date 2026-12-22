#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers/modules
# shellcheck disable=SC2034  # UI globals inspected by assertions
# shellcheck disable=SC2016  # code snippets are passed to a child test shell
# Coverage (v0.2.0 Stage 1): common terminal formatting module — capability
# detection, Unicode width/truncation/sanitization, cards/lists/messages,
# plain/ASCII/NO_COLOR fallback, Russian catalog, embedded UI synchronization.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

ROOT=$(mktemp -d "$TEST_BASE/v020ui.XXXXXX") || {
    echo "cannot create temp dir under $TEST_BASE" >&2
    exit 1
}
ALL_ROOTS="$ALL_ROOTS $ROOT"

UI_LIB="$REPO_DIR/lib/ui.sh"
I18N_LIB="$REPO_DIR/lib/i18n.sh"
EXPECTED_DIR="$TESTS_DIR/expected"

TERM=xterm
export TERM

printf '\n--- capabilities ---\n'
NO_COLOR=1 PSIPHON_PLAIN=1 PSIPHON_ASCII=0 COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; printf "%s %s %s %s %s\n" "$UI_COLOR" "$UI_ASCII" "$UI_CONTROL" "$UI_PLAIN" "$UI_ALTSCREEN"' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/cap.out" 2>&1
assert_eq "NO_COLOR disables color, keeps Unicode/plain flags" "0 0 0 1 0" "$(cat "$ROOT/cap.out")"

PSIPHON_PLAIN=1 PSIPHON_ASCII=0 TERM=dumb COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; printf "%s %s %s\n" "$UI_COLOR" "$UI_ASCII" "$UI_CONTROL"' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/cap.out" 2>&1
assert_eq "TERM=dumb forces ASCII and no control" "0 1 0" "$(cat "$ROOT/cap.out")"

PSIPHON_PLAIN=1 PSIPHON_ASCII=1 COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; printf "%s\n%s\n%s\n%s\n" "$UI_G_TL" "$UI_G_CONNECTED" "$UI_G_ELLIPSIS" "$UI_CARD_WIDTH"' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/cap.out" 2>&1
assert_eq "ASCII fallback glyphs" "+" "$(sed -n '1p' "$ROOT/cap.out")"
assert_eq "ASCII fallback connected symbol" "*" "$(sed -n '2p' "$ROOT/cap.out")"
assert_eq "ASCII fallback ellipsis" "..." "$(sed -n '3p' "$ROOT/cap.out")"
assert_eq "card width at 80 columns" "45" "$(sed -n '4p' "$ROOT/cap.out")"

test_width() {
    _tw_desc=$1
    _tw_in=$2
    _tw_exp=$3
    PSIPHON_PLAIN=1 PSIPHON_ASCII=0 COLUMNS=80 \
        "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; ui_width "$3"' _ "$UI_LIB" "$I18N_LIB" "$_tw_in" > "$ROOT/width.out" 2>&1
    assert_eq "$_tw_desc" "$_tw_exp" "$(cat "$ROOT/width.out")"
}

printf '\n--- display width / truncation / sanitize ---\n'
test_width "width ASCII" "abc" "3"
test_width "width Cyrillic" "Привет" "6"
test_width "width CJK wide" "漢字" "4"
test_width "width combining" "é" "1"
test_width "width ignores ANSI" "$(printf '\033[31mabc\033[0m')" "3"

PSIPHON_PLAIN=1 PSIPHON_ASCII=0 COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; ui_truncate "abcdefghij" 5' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/tr.out" 2>&1
assert_eq "truncate ASCII with ellipsis" "abcd…" "$(cat "$ROOT/tr.out")"

PSIPHON_PLAIN=1 PSIPHON_ASCII=1 COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; ui_truncate "abcdefghij" 5' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/tr.out" 2>&1
assert_eq "truncate ASCII fallback ellipsis" "ab..." "$(cat "$ROOT/tr.out")"

PSIPHON_PLAIN=1 PSIPHON_ASCII=0 COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; ui_truncate "Привет мир" 8' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/tr.out" 2>&1
assert_eq "truncate UTF-8 without breaking characters" "Привет …" "$(cat "$ROOT/tr.out")"

PSIPHON_PLAIN=1 PSIPHON_ASCII=0 COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; printf "%s" "$(ui_sanitize "$(printf "\033[31mred\033[0m\007\033]0;title\007 ok\tx")")"' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/san.out" 2>&1
assert_eq "sanitize strips CSI/OSC/BEL and maps tab to space" "red ok x" "$(cat "$ROOT/san.out")"

PSIPHON_PLAIN=1 PSIPHON_ASCII=0 COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; printf "%s" "$(ui_sanitize "$(printf "\302\23331mX")")"' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/san.out" 2>&1
assert_eq "sanitize strips UTF-8 C1 CSI" "31mX" "$(cat "$ROOT/san.out")"

printf '\n--- wrapping ---\n'
PSIPHON_PLAIN=1 PSIPHON_ASCII=0 COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; ui_wrap "one two three four five" 9' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/wrap.out" 2>&1
assert_eq "ui_wrap splits on words at visible width" "one two
three
four five" "$(cat "$ROOT/wrap.out")"

printf '\n--- i18n ---\n'
PSIPHON_PLAIN=1 PSIPHON_ASCII=0 PSIPHON_LANG=ru COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; ui_t st_connected; printf "%s" "$UI_MSG"' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/i18n.out" 2>&1
assert_eq "Russian catalog selected" "Подключено" "$(cat "$ROOT/i18n.out")"

PSIPHON_PLAIN=1 PSIPHON_ASCII=0 PSIPHON_LANG=en COLUMNS=80 \
    "$TEST_SHELL_BIN" -c '. "$1"; . "$2"; ui_init; ui_tf doctor_summary 18 1 0; printf "%s" "$UI_MSG"' _ "$UI_LIB" "$I18N_LIB" > "$ROOT/i18n.out" 2>&1
assert_eq "ui_tf three arguments" "18 OK · 1 WARN · 0 FAIL" "$(cat "$ROOT/i18n.out")"

en_keys=$(awk '/^ui_t_en\(\)/{f=1;next} f&&/^}/{exit} f&&/^        [A-Za-z0-9_]+\)/{sub(/\).*/,""); gsub(/^ +/,""); print}' "$I18N_LIB" | sort -u)
ru_keys=$(awk '/^ui_t_ru\(\)/{f=1;next} f&&/^}/{exit} f&&/^        [A-Za-z0-9_]+\)/{sub(/\).*/,""); gsub(/^ +/,""); print}' "$I18N_LIB" | sort -u)
if [ -n "$en_keys" ] && [ "$en_keys" = "$ru_keys" ]; then
    pass "en/ru catalogs contain the same keys"
else
    fail "en/ru catalog keys differ"
fi

printf '\n--- golden: cards/menu/components ---\n'
mkdir -p "$EXPECTED_DIR"
# Generate golden if missing only for initial development; CI requires exact files.
gen_golden() {
    _gg_name=$1
    _gg_mode=$2
    _gg_ascii=$3
    _gg_lang=$4
    _gg_file="$EXPECTED_DIR/$_gg_name"
    if [ ! -f "$_gg_file" ]; then
        fail "golden $_gg_name is missing"
        return 1
    fi
    PSIPHON_PLAIN=1 NO_COLOR=1 PSIPHON_ASCII="$_gg_ascii" PSIPHON_LANG="$_gg_lang" COLUMNS=80 TERM=xterm \
        "$TEST_SHELL_BIN" "$TESTS_DIR/ui_render_fixture.sh" "$_gg_mode" > "$ROOT/golden.out" 2> "$ROOT/golden.err"
    if diff -u "$_gg_file" "$ROOT/golden.out" > "$ROOT/golden.diff" 2>&1; then
        pass "golden $_gg_name matches"
    else
        fail "golden $_gg_name differs: $(head -n 8 "$ROOT/golden.diff" | tr '\n' ' ')"
    fi
}

gen_golden "ui-main-plain.txt" plain 0 en
gen_golden "ui-components-plain.txt" components 0 en
gen_golden "ui-main-ascii.txt" plain 1 en
gen_golden "ui-main-ru.txt" ru 0 ru

printf '\n--- embedded standalone UI synchronization ---\n'
if "$TEST_SHELL_BIN" "$REPO_DIR/tools/sync-ui.sh" --check > "$ROOT/sync.out" 2>&1; then
    pass "install.sh/uninstall.sh embedded UI block is in sync"
else
    fail "embedded UI block out of sync: $(cat "$ROOT/sync.out")"
fi

# Standalone install.sh must still parse and show help when copied alone.
mkdir -p "$ROOT/standalone"
cp "$REPO_DIR/install.sh" "$ROOT/standalone/install.sh"
cp "$REPO_DIR/uninstall.sh" "$ROOT/standalone/uninstall.sh"
if "$TEST_SHELL_BIN" "$ROOT/standalone/install.sh" --help > "$ROOT/standalone.out" 2>&1; then
    pass "standalone install.sh --help works without lib/"
else
    fail "standalone install.sh --help failed: $(head -n 3 "$ROOT/standalone.out" | tr '\n' ' ')"
fi
if "$TEST_SHELL_BIN" "$ROOT/standalone/uninstall.sh" --help > "$ROOT/standalone.out" 2>&1; then
    pass "standalone uninstall.sh --help works without lib/"
else
    fail "standalone uninstall.sh --help failed: $(head -n 3 "$ROOT/standalone.out" | tr '\n' ' ')"
fi

finish_tests
