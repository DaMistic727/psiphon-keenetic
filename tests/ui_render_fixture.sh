#!/bin/sh
# Deterministic Stage 1 UI component fixture used by golden tests.
# shellcheck disable=SC1091  # sourcing repository modules
# shellcheck disable=SC2034  # UI_LANG/UI_MSG/UI_* are read by helpers
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$TESTS_DIR/.." && pwd)
. "$REPO_DIR/lib/ui.sh"
. "$REPO_DIR/lib/i18n.sh"

ui_init

mode=${1:-plain}
case "$mode" in
    plain|ru)
        if [ "$mode" = ru ]; then
            UI_LANG=ru
        fi
        ui_t title_connection
        ui_card_begin "$UI_MSG"
        ui_t status; _lbl=$UI_MSG
        ui_t st_connected; ui_card_row "$_lbl" "$UI_G_CONNECTED $UI_MSG" ok
        ui_t region; _lbl=$UI_MSG
        ui_card_row "$_lbl" "NL · Netherlands"
        ui_t exit_ip; _lbl=$UI_MSG
        ui_card_row "$_lbl" "203.0.113.42"
        ui_t socks5; _lbl=$UI_MSG
        ui_card_row "$_lbl" "127.0.0.1:10810"
        ui_t uptime; _lbl=$UI_MSG
        ui_card_row "$_lbl" "2h 14m 08s"
        ui_card_end
        ui_t title_system
        ui_card_begin "$UI_MSG"
        ui_t memory_rss; _lbl=$UI_MSG
        ui_card_row "$_lbl" "48.2 MiB"
        ui_t watchdog; _lbl=$UI_MSG
        ui_t wd_active
        ui_card_row "$_lbl" "$UI_G_OK $UI_MSG" ok
        ui_card_end
        printf '\n'
        ui_t menu_connection; ui_menu_item 1 "$UI_MSG"
        ui_t menu_settings; ui_menu_item 2 "$UI_MSG"
        ui_t menu_diagnostics; ui_menu_item 3 "$UI_MSG"
        ui_t menu_update; ui_menu_item 4 "$UI_MSG"
        ui_t menu_uninstall; ui_menu_item 5 "$UI_MSG"
        printf '\n'
        ui_t menu_exit; ui_menu_item 0 "$UI_MSG"
        printf '\n'
        ui_t prompt_select_action; ui_prompt_line "$UI_MSG"; printf '\n'
        ;;
    components)
        ui_card_begin "Edit · SOCKS5 port"
        ui_card_row "Key" "SOCKS_PORT"
        ui_card_row "Current" "10810"
        ui_card_row "Allowed" "1..65535"
        ui_card_row "Default" "10810"
        ui_t applies; _lbl=$UI_MSG
        ui_t effect_restart_service
        ui_card_row "$_lbl" "$UI_MSG"
        ui_card_end
        printf '\n'
        ui_card_begin "Diagnostic report"
        ui_card_row "Output" "Local file only"
        ui_card_row "Privacy" "IPs, MAC, tokens masked"
        ui_card_row "Upload" "Never"
        ui_card_wrap "Reason" "wan-probe-failed (Upstream network unavailable)"
        ui_card_end
        printf '\n'
        ui_message_ok "Saved"
        ui_message_warn "Restart required"
        ui_message_error "Operation failed"
        ui_message_info "Local file only"
        printf '\n'
        ui_list_item 1 "SOCKS5 port" "10810"
        ui_list_item 2 "Watchdog" "Enabled"
        printf '\n'
        printf '  '; ui_progress_bar 42 100 24; printf ' 42%%\n'
        printf '  '; ui_progress_bar 100 100 24; printf ' 100%%\n'
        printf '\n'
        printf 'uptime: %s | %s | %s\n' "$(ui_format_uptime 8048)" "$(ui_format_uptime 68)" "$(ui_format_uptime 8)"
        printf 'mib: %s | bytes: %s\n' "$(ui_format_mib 49356)" "$(ui_format_bytes 5242880)"
        ;;
    *)
        printf 'unknown fixture mode: %s\n' "$mode" >&2
        exit 2
        ;;
esac
