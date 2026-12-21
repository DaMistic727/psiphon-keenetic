#!/bin/sh
# shellcheck disable=SC1091  # sourcing repository modules
# shellcheck disable=SC2034  # TUI_*/TS_* globals consumed by draw functions
# Deterministic renderer for TUI golden snapshots. Uses the mock backend and
# fixtures prepared in $MOCK_TUI_STATE; does not touch the real router.
set -u
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$TESTS_DIR/.." && pwd)
. "$REPO_DIR/lib/ui.sh"
. "$REPO_DIR/lib/i18n.sh"
. "$REPO_DIR/lib/countries.sh"
. "$REPO_DIR/lib/tui.sh"

screen=${1:-main}
ui_init
TUI_BACKEND=${PSIPHON_TUI_BACKEND:-$TESTS_DIR/mock-psiphon-backend.sh}
TUI_TMP="${MOCK_TUI_STATE:?}/work"
mkdir -p "$TUI_TMP"
chmod 700 "$TUI_TMP" 2>/dev/null || true
if ! tui_load_status; then
    printf 'fixture status error: %s\n' "$TUI_LOAD_ERR" >&2
    exit 1
fi
TUI_LATEST_STATE=${TUI_FIXTURE_LATEST_STATE:-unchecked}
TUI_LATEST_VERSION=${TUI_FIXTURE_LATEST_VERSION:-}
TUI_LATEST_INSTALLED=${TUI_FIXTURE_LATEST_INSTALLED:-}

case "$screen" in
    main) tui_draw_main ;;
    connection) tui_draw_connection ;;
    region)
        tui_load_regions
        tui_draw_region ;;
    settings) tui_draw_settings ;;
    proxy|watchdog|memory)
        tui_schema_load || {
            printf 'fixture schema error\n' >&2
            exit 1
        }
        case "$screen" in
            proxy) tui_draw_proxy_settings ;;
            watchdog) tui_draw_watchdog_settings ;;
            memory) tui_draw_memory_settings ;;
            export) tui_draw_export ;;
        esac ;;
    autostart) tui_draw_autostart ;;
    export) tui_draw_export ;;
    diagnostics) tui_draw_diagnostics ;;
    speedtest) tui_draw_speedtest_size ;;
    logs) tui_draw_logs ;;
    update) tui_draw_update ;;
    uninstall) tui_draw_uninstall ;;
    *)
        printf 'unknown fixture screen: %s\n' "$screen" >&2
        exit 2 ;;
esac
printf '\n'
