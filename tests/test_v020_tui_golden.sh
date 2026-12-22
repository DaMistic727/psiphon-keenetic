#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2016  # snippets are passed to child test shells
# shellcheck disable=SC2034  # UI/TUI globals consumed by fixture renderer
# Coverage (v0.2.0 Stage 2): golden snapshots of all TUI screens and states,
# plain/Unicode/ASCII/NO_COLOR/Russian/narrow variants, plus mock-backend
# no-network guarantees for rendering.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

ROOT=$(mktemp -d "$TEST_BASE/v020golden.XXXXXX") || {
    echo "cannot create temp dir under $TEST_BASE" >&2
    exit 1
}
ALL_ROOTS="$ALL_ROOTS $ROOT"

FIXTURES="$TESTS_DIR/fixtures/tui"
EXPECTED="$TESTS_DIR/expected"
MOCK_BACKEND="$TESTS_DIR/mock-psiphon-backend.sh"
FIXTURE_RENDER="$TESTS_DIR/tui_render_fixture.sh"
WRITE_GOLDEN=${PSIPHON_WRITE_GOLDEN:-0}

golden_case() {
    _gc_name=$1
    _gc_screen=$2
    _gc_status=$3
    _gc_regions=$4
    _gc_schema=$5
    shift 5
    _gc_state="$ROOT/state_$_gc_name"
    rm -rf "$_gc_state"
    mkdir -p "$_gc_state"
    cp "$FIXTURES/$_gc_status" "$_gc_state/status.kv"
    if [ "$_gc_schema" = yes ]; then
        cp "$FIXTURES/config.schema.tsv" "$_gc_state/config.schema.tsv"
    fi
    if [ "$_gc_regions" != none ]; then
        cp "$FIXTURES/$_gc_regions" "$_gc_state/regions.out"
    fi
    _gc_exp="$EXPECTED/tui-$_gc_name.txt"
    env MOCK_TUI_STATE="$_gc_state" PSIPHON_TUI_BACKEND="$MOCK_BACKEND" \
        PSIPHON_PLAIN=1 NO_COLOR=1 PSIPHON_ASCII=0 PSIPHON_LANG=en TERM=xterm COLUMNS=80 \
        "$@" "$TEST_SHELL_BIN" "$FIXTURE_RENDER" "$_gc_screen" \
        > "$_gc_state/out" 2> "$_gc_state/err"
    _gc_rc=$?
    if [ "$_gc_rc" != 0 ]; then
        fail "golden $_gc_name render rc=$_gc_rc: $(head -n 2 "$_gc_state/err" | tr '\n' ' ')"
        return 1
    fi
    if [ "$WRITE_GOLDEN" = 1 ]; then
        cp "$_gc_state/out" "$_gc_exp"
    fi
    if [ ! -f "$_gc_exp" ]; then
        fail "golden $_gc_name is missing"
        return 1
    fi
    if diff -u "$_gc_exp" "$_gc_state/out" > "$_gc_state/diff" 2>&1; then
        pass "golden tui-$_gc_name.txt matches"
    else
        fail "golden tui-$_gc_name.txt differs: $(head -n 6 "$_gc_state/diff" | tr '\n' ' ')"
    fi
}

printf '\n--- main screen states ---\n'
golden_case "main-connected" main status_connected.kv none no
golden_case "main-stopped" main status_stopped.kv none no
golden_case "main-connecting" main status_connecting.kv none no
golden_case "main-reconnecting" main status_reconnecting.kv none no
golden_case "main-backoff" main status_backoff.kv none no
golden_case "main-upstream-down" main status_upstream_down.kv none no
golden_case "main-local-error" main status_local_error.kv none no
golden_case "main-unknown" main status_unknown.kv none no

printf '\n--- main screen variants ---\n'
golden_case "main-ascii" main status_connected.kv none no PSIPHON_ASCII=1
golden_case "main-ru" main status_connected.kv none no PSIPHON_LANG=ru
golden_case "main-narrow40" main status_connected.kv none no COLUMNS=40
golden_case "main-compact34" main status_connected.kv none no COLUMNS=34

printf '\n--- connection and region ---\n'
golden_case "connection-connected" connection status_connected.kv none no
golden_case "connection-stopped" connection status_stopped.kv none no
golden_case "region-confirmed" region status_connected.kv regions_confirmed.kv no
golden_case "region-unreported" region status_connected.kv regions_unreported.kv no
golden_case "region-stale" region status_connected.kv regions_stale.kv no

printf '\n--- settings ---\n'
golden_case "settings" settings status_connected.kv none no
golden_case "proxy" proxy status_connected.kv none yes
golden_case "watchdog" watchdog status_connected.kv none yes
golden_case "memory" memory status_connected.kv none yes
golden_case "autostart-enabled" autostart status_connected.kv none no
golden_case "autostart-disabled" autostart status_autostart_disabled.kv none no
golden_case "export-http-disabled" export status_connected.kv none no
golden_case "export-http-enabled" export status_http_enabled.kv none no

printf '\n--- diagnostics ---\n'
golden_case "diagnostics" diagnostics status_connected.kv none no
golden_case "speedtest" speedtest status_connected.kv none no
golden_case "logs" logs status_connected.kv none no

printf '\n--- update and uninstall ---\n'
golden_case "update-unchecked" update status_connected.kv none no
golden_case "update-available" update status_connected.kv none no TUI_FIXTURE_LATEST_STATE=available TUI_FIXTURE_LATEST_VERSION=0.2.1
golden_case "update-uptodate" update status_connected.kv none no TUI_FIXTURE_LATEST_STATE=uptodate
golden_case "update-error" update status_connected.kv none no TUI_FIXTURE_LATEST_STATE=error
golden_case "update-no-rollback" update status_rollback_unavailable.kv none no
golden_case "uninstall-running" uninstall status_connected.kv none no
golden_case "uninstall-stopped" uninstall status_stopped.kv none no

printf '\n--- ASCII fallback for every screen ---\n'
for _scr in connection settings proxy watchdog memory autostart export diagnostics speedtest logs update uninstall; do
    _st=status_connected.kv
    _rg=none
    _sc=no
    case "$_scr" in
        region) _rg=regions_confirmed.kv ;;
        proxy|watchdog|memory) _sc=yes ;;
    esac
    if golden_case "ascii-$_scr" "$_scr" "$_st" "$_rg" "$_sc" PSIPHON_ASCII=1; then
        pass "ASCII fallback renders $_scr"
    fi
done
# region is not in the loop above; include it explicitly.
golden_case "ascii-region" region status_connected.kv regions_confirmed.kv no PSIPHON_ASCII=1

finish_tests
