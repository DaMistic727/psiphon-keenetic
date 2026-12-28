#!/bin/sh
# shellcheck disable=SC2329  # ops_lock_release is invoked via trap
# Standalone complete uninstaller for psiphon-keenetic (POSIX sh / BusyBox ash).
#
#   curl -fsSL <release>/uninstall.sh | sh
#   sh uninstall.sh [--yes] [--keep-config]
#
# Stops the service, kills any remaining project processes (including orphans
# whose PID files are already gone), removes every versioned library file,
# stable symlink, config, datastore, runtime socket/state/log directory and
# leftover installer/updater temp directory, then verifies that nothing is
# left. It does not depend on the installed psiphon CLI being present or valid.
#
# By default the removal is total: no settings, datastore, logs, PIDs or
# process traces remain. --keep-config keeps only the real settings.conf and
# datastore data directory. Test hook: PSIPHON_ROOT relocates /opt and /tmp.


# >>> psiphon-ui (generated from lib/ui.sh + lib/i18n.sh; run tools/sync-ui.sh) >>>
# Do not edit this block by hand. Embedded for standalone install.sh /
# uninstall.sh; canonical source is lib/ui.sh + lib/i18n.sh.
# shellcheck disable=SC2034  # UI_* globals form the public formatting API
# shellcheck disable=SC2016  # awk programs are single-quoted and not shell-expanded
# Shared terminal formatting for psiphon-keenetic.
#
# POSIX sh / BusyBox ash compatible. No Bash, tput, locale or terminfo
# dependency. All external/untrusted strings must pass through ui_sanitize
# before being rendered, and no data is ever evaluated with eval/source.

UI_INITIALIZED=0
UI_TTY=0
UI_RICH=0
UI_CONTROL=0
UI_COLOR=0
UI_ASCII=0
UI_PLAIN=0
UI_LANG=en
UI_MB_LOCALE=0
UI_WIDTH=80
UI_ALTSCREEN=1
UI_ALT_ACTIVE=0
UI_SCREEN_ACTIVE=0

UI_C_TITLE=""
UI_C_ACCENT=""
UI_C_OK=""
UI_C_WARN=""
UI_C_ERROR=""
UI_C_VALUE=""
UI_C_DIM=""
UI_C_RESET=""

UI_G_TL="+"
UI_G_TR="+"
UI_G_BL="+"
UI_G_BR="+"
UI_G_H="-"
UI_G_V="|"
UI_G_DOT="-"
UI_G_ARROW=">"
UI_G_OK="+"
UI_G_FAIL="x"
UI_G_WARN="!"
UI_G_INFO="-"
UI_G_STOP="o"
UI_G_CONNECTED="*"
UI_G_CONNECTING="~"
UI_G_UNKNOWN="?"
UI_G_CHECK="+"
UI_G_EMDASH="-"
UI_G_ELLIPSIS="..."
UI_G_BAR_DONE="#"
UI_G_BAR_REST="-"
UI_G_BULLET="*"
UI_G_WARN_STATE="!"

UI_CARD_WIDTH=45
UI_CARD_CONTENT=41
UI_CARD_LABEL_WIDTH=13
UI_CARD_COMPACT=0
UI_CARD_OPEN=0
UI_MSG=""
UI_RESULT=""

# ---------------------------------------------------------------------------
# UTF-8 helpers implemented in POSIX awk (byte-safe regardless of locale)
# ---------------------------------------------------------------------------

# Sanitizes control characters and ANSI/OSC/CSI escape sequences. UTF-8
# multibyte sequences are preserved except UTF-8 encoded C1 controls.
ui_sanitize_stream() {
    LC_ALL=C awk '
        BEGIN {
            for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
        }
        function byte(s, i) {
            return ORD[substr(s, i, 1)] + 0
        }
        function clean(s,    i, n, b, c, nb, out) {
            out = ""
            i = 1
            n = length(s)
            while (i <= n) {
                c = substr(s, i, 1)
                b = byte(s, i)
                if (b == 27) {
                    i++
                    if (i > n) break
                    c = substr(s, i, 1)
                    b = byte(s, i)
                    if (c == "[") {
                        i++
                        while (i <= n) {
                            b = byte(s, i)
                            if (b >= 64 && b <= 126) { i++; break }
                            i++
                        }
                    } else if (c == "]") {
                        i++
                        while (i <= n) {
                            b = byte(s, i)
                            if (b == 7) { i++; break }
                            if (b == 27 && i < n && byte(s, i + 1) == 92) { i += 2; break }
                            i++
                        }
                    } else if (c == "P" || c == "^" || c == "_") {
                        i++
                        while (i <= n) {
                            b = byte(s, i)
                            if (b == 27 && i < n && byte(s, i + 1) == 92) { i += 2; break }
                            i++
                        }
                    } else if (c == "(" || c == ")") {
                        i += 2
                    } else {
                        if (b >= 32 && b <= 126) i++
                    }
                    continue
                }
                if (b == 7 || b == 13 || b == 127) { i++; continue }
                if (b == 9) { out = out " "; i++; continue }
                if (b == 10) { out = out "\n"; i++; continue }
                if (b < 32) { i++; continue }
                if (b == 194 && i < n) {
                    nb = byte(s, i + 1)
                    if (nb >= 128 && nb <= 159) { i += 2; continue }
                }
                out = out c
                i++
            }
            return out
        }
        { print clean($0) }
    '
}

ui_sanitize() {
    _uis_in=${1:-}
    if [ -z "$_uis_in" ]; then
        return 0
    fi
    case "$_uis_in" in
        *[[:cntrl:]]*)
            ;;
        *"${UI_C2_BYTE:-}"*)
            ;;
        *)
            printf '%s' "$_uis_in"
            return 0
            ;;
    esac
    printf '%s' "$_uis_in" | ui_sanitize_stream
}

# Prints visible display width. Printable-ASCII fast path avoids any fork;
# anything else (UTF-8 multibyte, combining marks, controls) uses LC_ALL=C awk.
ui_width() {
    _uiw_in=${1:-}
    if [ -z "$_uiw_in" ]; then
        printf '0'
        return 0
    fi
    case "$_uiw_in" in
        *[!\ -~]*)
            ;;
        *)
            printf '%s' "${#_uiw_in}"
            return 0
            ;;
    esac
    printf '%s' "$_uiw_in" | LC_ALL=C awk '
        BEGIN {
            for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
        }
        function byte(s, i) {
            return ORD[substr(s, i, 1)] + 0
        }
        function cp_width(cp) {
            if (cp == 0) return 0
            if (cp < 32 || (cp >= 127 && cp < 160)) return 0
            if (cp == 8203) return 0
            if (cp >= 8204 && cp <= 8207) return 0
            if (cp == 8205) return 0
            if (cp >= 8288 && cp <= 8303) return 0
            if (cp >= 768 && cp <= 879) return 0
            if (cp >= 6832 && cp <= 6911) return 0
            if (cp >= 7616 && cp <= 7679) return 0
            if (cp >= 8400 && cp <= 8447) return 0
            if (cp >= 65024 && cp <= 65039) return 0
            if (cp >= 65056 && cp <= 65071) return 0
            if (cp == 65279) return 0
            if (cp >= 4352 && cp <= 4447) return 2
            if (cp >= 11904 && cp <= 12350) return 2
            if (cp >= 12353 && cp <= 13311) return 2
            if (cp >= 13312 && cp <= 19903) return 2
            if (cp >= 19968 && cp <= 40959) return 2
            if (cp >= 40960 && cp <= 42191) return 2
            if (cp >= 44032 && cp <= 55203) return 2
            if (cp >= 63744 && cp <= 64255) return 2
            if (cp >= 65040 && cp <= 65049) return 2
            if (cp >= 65072 && cp <= 65135) return 2
            if (cp >= 65280 && cp <= 65376) return 2
            if (cp >= 65504 && cp <= 65510) return 2
            if (cp >= 127744 && cp <= 129791) return 2
            if (cp >= 131072 && cp <= 262141) return 2
            return 1
        }
        function utf8_width(s,    i, n, b, cp, need, j, ok) {
            i = 1
            n = length(s)
            w = 0
            while (i <= n) {
                b = byte(s, i)
                if (b == 27) {
                    # Skip ESC [ ... final, ESC ] ... BEL/ST
                    i++
                    if (i > n) break
                    c = substr(s, i, 1)
                    if (c == "[") {
                        i++
                        while (i <= n) {
                            b = byte(s, i)
                            if (b >= 64 && b <= 126) { i++; break }
                            i++
                        }
                    } else if (c == "]") {
                        i++
                        while (i <= n) {
                            b = byte(s, i)
                            if (b == 7) { i++; break }
                            if (b == 27 && i < n && byte(s, i + 1) == 92) { i += 2; break }
                            i++
                        }
                    } else {
                        if (byte(s, i) >= 32 && byte(s, i) <= 126) i++
                    }
                    continue
                }
                if (b < 32) { i++; continue }
                if (b < 128) { w += cp_width(b); i++; continue }
                need = -1
                if (b >= 194 && b <= 223) { cp = b - 192; need = 1 }
                else if (b >= 224 && b <= 239) { cp = b - 224; need = 2 }
                else if (b >= 240 && b <= 244) { cp = b - 240; need = 3 }
                if (need < 0) { w += 1; i++; continue }
                if (i + need > n) { w += 1; i++; continue }
                ok = 1
                for (j = 1; j <= need; j++) {
                    nb = byte(s, i + j)
                    if (nb < 128 || nb > 191) { ok = 0; break }
                    cp = cp * 64 + (nb - 128)
                }
                if (!ok) { w += 1; i++; continue }
                w += cp_width(cp)
                i += need + 1
            }
            return w
        }
        { printf "%d", utf8_width($0) }
    '
}

# Truncates to a visible width, appending ellipsis when needed.
# Usage: ui_truncate TEXT WIDTH [ELLIPSIS]
ui_truncate() {
    _uit_in=${1:-}
    _uit_w=${2:-0}
    _uit_e=${3:-$UI_G_ELLIPSIS}
    case "$_uit_w" in ''|*[!0-9]*) _uit_w=0 ;; esac
    if [ "$_uit_w" -le 0 ]; then
        return 0
    fi
    case "$_uit_in" in
        *[!\ -~]*) ;;
        *)
            if [ "${#_uit_in}" -le "$_uit_w" ]; then
                printf '%s' "$_uit_in"
                return 0
            fi
            ;;
    esac
    UI_TRUNC_TEXT=$_uit_in UI_TRUNC_WIDTH=$_uit_w UI_TRUNC_ELLIPSIS=$_uit_e LC_ALL=C awk '
        BEGIN {
            for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
            text = ENVIRON["UI_TRUNC_TEXT"]
            limit = ENVIRON["UI_TRUNC_WIDTH"] + 0
            ell = ENVIRON["UI_TRUNC_ELLIPSIS"]
        }
        function byte(s, i) {
            return ORD[substr(s, i, 1)] + 0
        }
        function cp_width(cp) {
            if (cp == 0) return 0
            if (cp < 32 || (cp >= 127 && cp < 160)) return 0
            if (cp >= 768 && cp <= 879) return 0
            if (cp >= 6832 && cp <= 6911) return 0
            if (cp >= 7616 && cp <= 7679) return 0
            if (cp >= 8400 && cp <= 8447) return 0
            if (cp == 8203 || cp == 8205 || cp == 65279) return 0
            if (cp >= 8204 && cp <= 8207) return 0
            if (cp >= 8288 && cp <= 8303) return 0
            if (cp >= 65024 && cp <= 65039) return 0
            if (cp >= 65056 && cp <= 65071) return 0
            if (cp >= 4352 && cp <= 4447) return 2
            if (cp >= 11904 && cp <= 12350) return 2
            if (cp >= 12353 && cp <= 13311) return 2
            if (cp >= 13312 && cp <= 19903) return 2
            if (cp >= 19968 && cp <= 40959) return 2
            if (cp >= 40960 && cp <= 42191) return 2
            if (cp >= 44032 && cp <= 55203) return 2
            if (cp >= 63744 && cp <= 64255) return 2
            if (cp >= 65040 && cp <= 65049) return 2
            if (cp >= 65072 && cp <= 65135) return 2
            if (cp >= 65280 && cp <= 65376) return 2
            if (cp >= 65504 && cp <= 65510) return 2
            if (cp >= 127744 && cp <= 129791) return 2
            if (cp >= 131072 && cp <= 262141) return 2
            return 1
        }
        function decode(s, i, n,    b, cp, need, j, nb, ok) {
            b = byte(s, i)
            if (b < 128) { DECODE_LEN = 1; return b }
            if (b >= 194 && b <= 223) { cp = b - 192; need = 1 }
            else if (b >= 224 && b <= 239) { cp = b - 224; need = 2 }
            else if (b >= 240 && b <= 244) { cp = b - 240; need = 3 }
            else return -1
            if (i + need > n) return -1
            ok = 1
            for (j = 1; j <= need; j++) {
                nb = byte(s, i + j)
                if (nb < 128 || nb > 191) { ok = 0; break }
                cp = cp * 64 + (nb - 128)
            }
            if (!ok) return -1
            DECODE_LEN = need + 1
            return cp
        }
        function run(    i, n, out, w, ew, total, cp, clen, ew_used, budget) {
            n = length(text)
            # total visible width
            i = 1; total = 0
            while (i <= n) {
                cp = decode(text, i, n)
                if (cp < 0) { total += 1; i++ } else { total += cp_width(cp); i += DECODE_LEN }
            }
            if (total <= limit) { printf "%s", text; return }
            # ellipsis width
            ew = 0; i = 1
            while (i <= length(ell)) {
                cp = decode(ell, i, length(ell))
                if (cp < 0) { ew += 1; i++ } else { ew += cp_width(cp); i += DECODE_LEN }
            }
            if (ew > limit) { ell = ""; ew = 0 }
            budget = limit - ew
            out = ""; w = 0; ew_used = 0; i = 1
            while (i <= n) {
                cp = decode(text, i, n)
                if (cp < 0) { clen = 1; cw = 1 }
                else { clen = DECODE_LEN; cw = cp_width(cp) }
                if (w + cw > budget) break
                out = out substr(text, i, clen)
                w += cw
                i += clen
            }
            printf "%s%s", out, ell
        }
        END { run() }
    ' </dev/null
}

# Pads text with spaces to a visible width (does not truncate).
ui_pad() {
    _uip_in=${1:-}
    _uip_w=${2:-0}
    case "$_uip_w" in ''|*[!0-9]*) _uip_w=0 ;; esac
    _uip_cur=$(ui_width "$_uip_in")
    _uip_fill=$((_uip_w - _uip_cur))
    if [ "$_uip_fill" -lt 0 ]; then
        _uip_fill=0
    fi
    printf '%s' "$_uip_in"
    if [ "$_uip_fill" -gt 0 ]; then
        _uip_spaces=$(ui_repeat ' ' "$_uip_fill")
        printf '%s' "$_uip_spaces"
    fi
}

ui_repeat() {
    _uir_ch=${1:-}
    _uir_n=${2:-0}
    case "$_uir_n" in ''|*[!0-9]*) _uir_n=0 ;; esac
    _uir_out=""
    while [ "$_uir_n" -gt 0 ]; do
        _uir_out="${_uir_out}${_uir_ch}"
        _uir_n=$((_uir_n - 1))
    done
    printf '%s' "$_uir_out"
}

# Wraps text by visible width, one line per output line.
ui_wrap() {
    _uiwr_in=${1:-}
    _uiwr_w=${2:-0}
    case "$_uiwr_w" in ''|*[!0-9]*|0) _uiwr_w=1 ;; esac
    UI_WRAP_TEXT=$_uiwr_in UI_WRAP_WIDTH=$_uiwr_w LC_ALL=C awk '
        BEGIN {
            for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
            text = ENVIRON["UI_WRAP_TEXT"]
            width = ENVIRON["UI_WRAP_WIDTH"] + 0
        }
        function byte(s, i) { return ORD[substr(s, i, 1)] + 0 }
        function cp_width(cp) {
            if (cp < 32) return 0
            if (cp >= 768 && cp <= 879) return 0
            if (cp == 8203 || cp == 8205 || cp == 65279) return 0
            if (cp >= 8204 && cp <= 8207) return 0
            if (cp >= 8288 && cp <= 8303) return 0
            if (cp >= 65024 && cp <= 65039) return 0
            if (cp >= 4352 && cp <= 4447) return 2
            if (cp >= 11904 && cp <= 12350) return 2
            if (cp >= 12353 && cp <= 13311) return 2
            if (cp >= 13312 && cp <= 19903) return 2
            if (cp >= 19968 && cp <= 40959) return 2
            if (cp >= 40960 && cp <= 42191) return 2
            if (cp >= 44032 && cp <= 55203) return 2
            if (cp >= 63744 && cp <= 64255) return 2
            if (cp >= 65040 && cp <= 65049) return 2
            if (cp >= 65072 && cp <= 65135) return 2
            if (cp >= 65280 && cp <= 65376) return 2
            if (cp >= 65504 && cp <= 65510) return 2
            if (cp >= 127744 && cp <= 129791) return 2
            if (cp >= 131072 && cp <= 262141) return 2
            return 1
        }
        function decode(s, i, n,    b, cp, need, j, nb, ok) {
            b = byte(s, i)
            if (b < 128) { DECODE_LEN = 1; return b }
            if (b >= 194 && b <= 223) { cp = b - 192; need = 1 }
            else if (b >= 224 && b <= 239) { cp = b - 224; need = 2 }
            else if (b >= 240 && b <= 244) { cp = b - 240; need = 3 }
            else return -1
            if (i + need > n) return -1
            ok = 1
            for (j = 1; j <= need; j++) {
                nb = byte(s, i + j)
                if (nb < 128 || nb > 191) { ok = 0; break }
                cp = cp * 64 + (nb - 128)
            }
            if (!ok) return -1
            DECODE_LEN = need + 1
            return cp
        }
        function visible(s,    i, n, w, cp) {
            i = 1; n = length(s); w = 0
            while (i <= n) {
                cp = decode(s, i, n)
                if (cp < 0) { w += 1; i++ } else { w += cp_width(cp); i += DECODE_LEN }
            }
            return w
        }
        function add_word(line, word,    cand) {
            if (line == "") return word
            cand = line " " word
            if (visible(cand) <= width) return cand
            printf "%s\n", line
            return word
        }
        function emit(    s, i, n, ch, word, line, b, cp) {
            s = text
            n = length(s)
            line = ""
            word = ""
            i = 1
            while (i <= n) {
                b = byte(s, i)
                if (b == 32 || b == 9 || b == 10) {
                    if (word != "") {
                        line = add_word(line, word)
                        word = ""
                    }
                    if (b == 10) {
                        if (line != "") printf "%s\n", line
                        line = ""
                    }
                    i++
                    continue
                }
                cp = decode(s, i, n)
                if (cp < 0) { ch = substr(s, i, 1); i++ }
                else { ch = substr(s, i, DECODE_LEN); i += DECODE_LEN }
                # Break overlong single words by display width
                if (visible(word ch) > width && word != "") {
                    line = add_word(line, word)
                    word = ""
                }
                word = word ch
                while (visible(word) > width) {
                    # split a wide character/word chunk safely
                    j = 1; part = ""; pw = 0
                    while (j <= length(word)) {
                        cp = decode(word, j, length(word))
                        cw = (cp < 0) ? 1 : cp_width(cp)
                        if (pw + cw > width) break
                        part = part substr(word, j, (cp < 0) ? 1 : DECODE_LEN)
                        pw += cw
                        j += (cp < 0) ? 1 : DECODE_LEN
                    }
                    if (part == "") break
                    printf "%s\n", part
                    word = substr(word, j)
                }
            }
            if (word != "") line = add_word(line, word)
            if (line != "") printf "%s\n", line
        }
        END { emit() }
    ' </dev/null
}

# ---------------------------------------------------------------------------
# Initialization / capabilities
# ---------------------------------------------------------------------------

ui_init() {
    UI_LANG=en
    case "${PSIPHON_LANG:-}" in
        ru|ru_*|RU|RU_*) UI_LANG=ru ;;
    esac

    _ui_locale="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
    UI_MB_LOCALE=0
    case "$_ui_locale" in
        *UTF-8*|*utf8*|*UTF8*|*utf-8*) UI_MB_LOCALE=1 ;;
    esac

    UI_TTY=0
    if [ -t 1 ]; then
        UI_TTY=1
    fi

    UI_PLAIN=0
    case "${PSIPHON_PLAIN:-}" in
        1|yes|true) UI_PLAIN=1 ;;
    esac

    case "${TERM:-}" in
        ''|dumb)
            UI_ASCII=1
            ;;
        *)
            case "${PSIPHON_ASCII:-}" in
                1|yes|true) UI_ASCII=1 ;;
                0|no|false) UI_ASCII=0 ;;
                *)
                    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
                        C|POSIX) UI_ASCII=1 ;;
                        *) UI_ASCII=0 ;;
                    esac
                    ;;
            esac
            ;;
    esac
    case "$UI_ASCII" in 1) _ui_alpha=0 ;; *) _ui_alpha=1 ;; esac

    UI_RICH=0
    if [ "$UI_TTY" = 1 ] && [ "$UI_PLAIN" = 0 ]; then
        case "${TERM:-}" in
            ''|dumb) UI_RICH=0 ;;
            *) UI_RICH=1 ;;
        esac
    fi
    UI_CONTROL=$UI_RICH
    UI_COLOR=$UI_RICH
    if [ -n "${NO_COLOR:-}" ]; then
        UI_COLOR=0
    fi

    UI_ALTSCREEN=1
    if [ "$UI_CONTROL" != 1 ]; then
        UI_ALTSCREEN=0
    fi
    case "${PSIPHON_TUI_ALTSCREEN:-}" in
        0|no|false|off) UI_ALTSCREEN=0 ;;
    esac
    UI_ALT_ACTIVE=0
    UI_SCREEN_ACTIVE=0

    _ui_esc=$(printf '\033')
    if [ "$UI_COLOR" = 1 ]; then
        UI_C_TITLE="${_ui_esc}[1;36m"
        UI_C_ACCENT="${_ui_esc}[0;36m"
        UI_C_OK="${_ui_esc}[1;32m"
        UI_C_WARN="${_ui_esc}[1;33m"
        UI_C_ERROR="${_ui_esc}[1;31m"
        UI_C_VALUE="${_ui_esc}[1m"
        UI_C_DIM="${_ui_esc}[0;90m"
        UI_C_RESET="${_ui_esc}[0m"
    else
        UI_C_TITLE=""
        UI_C_ACCENT=""
        UI_C_OK=""
        UI_C_WARN=""
        UI_C_ERROR=""
        UI_C_VALUE=""
        UI_C_DIM=""
        UI_C_RESET=""
    fi

    UI_C2_BYTE=$(printf '\302')
    if [ "$_ui_alpha" = 1 ]; then
        UI_G_TL="╭"
        UI_G_TR="╮"
        UI_G_BL="╰"
        UI_G_BR="╯"
        UI_G_H="─"
        UI_G_V="│"
        UI_G_DOT="·"
        UI_G_ARROW="❯"
        UI_G_OK="✓"
        UI_G_FAIL="×"
        UI_G_WARN="!"
        UI_G_INFO="·"
        UI_G_STOP="○"
        UI_G_CONNECTED="●"
        UI_G_CONNECTING="◌"
        UI_G_UNKNOWN="?"
        UI_G_CHECK="✓"
        UI_G_EMDASH="—"
        UI_G_ELLIPSIS="…"
        UI_G_BAR_DONE="━"
        UI_G_BAR_REST="─"
        UI_G_BULLET="•"
        UI_G_WARN_STATE="!"
    else
        UI_G_TL="+"
        UI_G_TR="+"
        UI_G_BL="+"
        UI_G_BR="+"
        UI_G_H="-"
        UI_G_V="|"
        UI_G_DOT="-"
        UI_G_ARROW=">"
        UI_G_OK="+"
        UI_G_FAIL="x"
        UI_G_WARN="!"
        UI_G_INFO="*"
        UI_G_STOP="o"
        UI_G_CONNECTED="*"
        UI_G_CONNECTING="~"
        UI_G_UNKNOWN="?"
        UI_G_CHECK="+"
        UI_G_EMDASH="-"
        UI_G_ELLIPSIS="..."
        UI_G_BAR_DONE="#"
        UI_G_BAR_REST="-"
        UI_G_BULLET="*"
        UI_G_WARN_STATE="!"
    fi

    _ui_cols=""
    case "${COLUMNS:-}" in
        ''|*[!0-9]*|0) ;;
        *) _ui_cols=$COLUMNS ;;
    esac
    if [ -z "$_ui_cols" ] && [ "$UI_TTY" = 1 ] && command -v stty >/dev/null 2>&1; then
        _ui_size=$(stty size < /dev/tty 2>/dev/null || true)
        _ui_cols=${_ui_size#* }
        case "$_ui_cols" in
            ''|*[!0-9]*|0) _ui_cols="" ;;
        esac
    fi
    if [ -z "$_ui_cols" ]; then
        _ui_cols=80
    fi
    if [ "$_ui_cols" -lt 20 ] 2>/dev/null; then
        _ui_cols=20
    fi
    UI_WIDTH=$_ui_cols

    UI_CARD_WIDTH=45
    if [ "$UI_WIDTH" -lt 47 ]; then
        UI_CARD_WIDTH=$((UI_WIDTH - 2))
    fi
    if [ "$UI_CARD_WIDTH" -lt 24 ]; then
        UI_CARD_WIDTH=24
    fi
    UI_CARD_CONTENT=$((UI_CARD_WIDTH - 4))
    UI_CARD_LABEL_WIDTH=13
    UI_CARD_COMPACT=0
    if [ "$UI_WIDTH" -lt 36 ]; then
        UI_CARD_COMPACT=1
    fi
    UI_CARD_OPEN=0
    UI_INITIALIZED=1
    return 0
}


# Folds typographic punctuation in catalog strings for ASCII fallback mode.
ui_ascii_fold_msg() {
    if [ "${UI_ASCII:-0}" != 1 ]; then
        return 0
    fi
    _uaf_s=${UI_MSG:-}
    while :; do
        case "$_uaf_s" in
            *"…"*) _uaf_s="${_uaf_s%%"…"*}...${_uaf_s#*"…"}" ;;
            *"–"*) _uaf_s="${_uaf_s%%"–"*}-${_uaf_s#*"–"}" ;;
            *"—"*) _uaf_s="${_uaf_s%%"—"*}-${_uaf_s#*"—"}" ;;
            *"·"*) _uaf_s="${_uaf_s%%"·"*}-${_uaf_s#*"·"}" ;;
            *"›"*) _uaf_s="${_uaf_s%%"›"*}>${_uaf_s#*"›"}" ;;
            *"«"*) _uaf_s="${_uaf_s%%"«"*}<${_uaf_s#*"«"}" ;;
            *"»"*) _uaf_s="${_uaf_s%%"»"*}>${_uaf_s#*"»"}" ;;
            *) break ;;
        esac
    done
    UI_MSG=$_uaf_s
}
# ---------------------------------------------------------------------------
# Styles and screen control
# ---------------------------------------------------------------------------

ui_style() {
    _uis_name=${1:-}
    case "$_uis_name" in
        title) UI_STYLE=$UI_C_TITLE ;;
        accent) UI_STYLE=$UI_C_ACCENT ;;
        ok) UI_STYLE=$UI_C_OK ;;
        warn) UI_STYLE=$UI_C_WARN ;;
        error) UI_STYLE=$UI_C_ERROR ;;
        value) UI_STYLE=$UI_C_VALUE ;;
        dim) UI_STYLE=$UI_C_DIM ;;
        reset) UI_STYLE=$UI_C_RESET ;;
        *) UI_STYLE="" ;;
    esac
}

ui_paint() {
    _uipa_name=${1:-}
    _uipa_text=${2:-}
    ui_style "$_uipa_name"
    if [ -n "$UI_STYLE" ]; then
        printf '%s%s%s' "$UI_STYLE" "$_uipa_text" "$UI_C_RESET"
    else
        printf '%s' "$_uipa_text"
    fi
}

# Enters the interactive TUI screen: alternate screen when allowed, then clear.
ui_screen_enter() {
    UI_SCREEN_ACTIVE=1
    if [ "$UI_CONTROL" = 1 ]; then
        if [ "$UI_ALTSCREEN" = 1 ] && [ "$UI_ALT_ACTIVE" = 0 ]; then
            printf '\033[?1049h'
            UI_ALT_ACTIVE=1
        fi
        printf '\033[H\033[2J'
    fi
}

ui_screen_clear() {
    if [ "$UI_CONTROL" = 1 ]; then
        printf '\033[H\033[2J'
    elif [ "$UI_SCREEN_ACTIVE" = 1 ]; then
        printf '\n'
    fi
}

# Restores the terminal (leaves alternate screen and resets attributes).
# Safe to call repeatedly; used before long actions, errors and on signals.
ui_restore_terminal() {
    if [ "$UI_CONTROL" = 1 ]; then
        if [ "$UI_ALT_ACTIVE" = 1 ]; then
            printf '\033[?25h\033[?1049l'
            UI_ALT_ACTIVE=0
        fi
        printf '%s' "$UI_C_RESET"
    fi
    UI_SCREEN_ACTIVE=0
    return 0
}

ui_screen_leave() {
    ui_restore_terminal
}

# ---------------------------------------------------------------------------
# Cards and rows
# ---------------------------------------------------------------------------

_ui_card_top() {
    _ct_title=${1:-}
    _ct_title=$(ui_sanitize "$_ct_title")
    _ct_title=$(ui_truncate "$_ct_title" "$((UI_CARD_WIDTH - 6))")
    _ct_tw=$(ui_width "$_ct_title")
    _ct_dashes=$((UI_CARD_WIDTH - 5 - _ct_tw))
    if [ "$_ct_dashes" -lt 0 ]; then
        _ct_dashes=0
    fi
    _ct_line=$(ui_repeat "$UI_G_H" "$_ct_dashes")
    if [ "$UI_COLOR" = 1 ]; then
        printf '%s%s%s%s' "$UI_C_DIM" "$UI_G_TL" "$UI_G_H" "$UI_C_RESET"
        printf ' %s%s%s ' "$UI_C_TITLE" "$_ct_title" "$UI_C_RESET"
        printf '%s%s%s%s\n' "$UI_C_DIM" "$_ct_line" "$UI_G_TR" "$UI_C_RESET"
    else
        printf '%s%s %s %s%s\n' "$UI_G_TL" "$UI_G_H" "$_ct_title" "$_ct_line" "$UI_G_TR"
    fi
}

ui_card_begin() {
    UI_CARD_OPEN=1
    UI_CARD_TITLE=${1:-}
    if [ "$UI_CARD_COMPACT" = 1 ]; then
        UI_CARD_TITLE=$(ui_sanitize "$UI_CARD_TITLE")
        if [ "$UI_COLOR" = 1 ]; then
            printf ' %s%s%s\n' "$UI_C_TITLE" "$UI_CARD_TITLE" "$UI_C_RESET"
        else
            printf ' %s\n' "$UI_CARD_TITLE"
        fi
        return 0
    fi
    _ui_card_top "$UI_CARD_TITLE"
}

ui_card_end() {
    UI_CARD_OPEN=0
    if [ "$UI_CARD_COMPACT" = 1 ]; then
        return 0
    fi
    _uce_line=$(ui_repeat "$UI_G_H" "$((UI_CARD_WIDTH - 2))")
    if [ "$UI_COLOR" = 1 ]; then
        printf '%s%s%s%s%s\n' "$UI_C_DIM" "$UI_G_BL" "$_uce_line" "$UI_G_BR" "$UI_C_RESET"
    else
        printf '%s%s%s\n' "$UI_G_BL" "$_uce_line" "$UI_G_BR"
    fi
}

# Internal: prints one full-width content line (already styled) inside a card.
_card_line_print() {
    _ucl_in=${1:-}
    _ucl_len=$(ui_width "$_ucl_in")
    _ucl_fill=$((UI_CARD_CONTENT - _ucl_len))
    if [ "$_ucl_fill" -lt 0 ]; then
        _ucl_fill=0
    fi
    _ucl_spaces=$(ui_repeat ' ' "$_ucl_fill")
    if [ "$UI_COLOR" = 1 ]; then
        printf '%s%s%s %s%s %s%s%s\n' "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET" "$_ucl_in" "$_ucl_spaces" "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET"
    else
        printf '%s %s%s %s\n' "$UI_G_V" "$_ucl_in" "$_ucl_spaces" "$UI_G_V"
    fi
}

ui_card_row() {
    _ucr_label=${1:-}
    _ucr_value=${2:-}
    _ucr_style=${3:-}
    _ucr_label=$(ui_sanitize "$_ucr_label")
    _ucr_value=$(ui_sanitize "$_ucr_value")
    if [ "$UI_CARD_COMPACT" = 1 ]; then
        _ucr_lw=11
        _ucr_label=$(ui_truncate "$_ucr_label" "$_ucr_lw")
        _ucr_prefix="  $(ui_pad "$_ucr_label" "$_ucr_lw"): "
        _ucr_avail=$((UI_WIDTH - 14))
        if [ "$_ucr_avail" -lt 1 ]; then _ucr_avail=1; fi
        _ucr_value=$(ui_truncate "$_ucr_value" "$_ucr_avail")
        if [ "$UI_COLOR" = 1 ]; then
            ui_style "$_ucr_style"
            if [ -n "$UI_STYLE" ]; then
                printf '%s%s%s%s\n' "$_ucr_prefix" "$UI_STYLE" "$_ucr_value" "$UI_C_RESET"
            else
                printf '%s%s\n' "$_ucr_prefix" "$_ucr_value"
            fi
        else
            printf '%s%s\n' "$_ucr_prefix" "$_ucr_value"
        fi
        return 0
    fi
    _ucr_lw=$UI_CARD_LABEL_WIDTH
    _ucr_vw=$((UI_CARD_CONTENT - _ucr_lw))
    if [ "$_ucr_vw" -lt 1 ]; then _ucr_vw=1; fi
    _ucr_label=$(ui_truncate "$_ucr_label" "$((_ucr_lw - 1))")
    _ucr_lp=$(ui_pad "$_ucr_label" "$_ucr_lw")
    _ucr_value=$(ui_truncate "$_ucr_value" "$_ucr_vw")
    _ucr_lw_actual=$(ui_width "$_ucr_value")
    _ucr_fill=$((_ucr_vw - _ucr_lw_actual))
    if [ "$_ucr_fill" -lt 0 ]; then _ucr_fill=0; fi
    _ucr_spaces=$(ui_repeat ' ' "$_ucr_fill")
    if [ "$UI_COLOR" = 1 ]; then
        ui_style "$_ucr_style"
        _ucr_vstyle=$UI_STYLE
        printf '%s%s%s ' "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET"
        printf '%s%s%s' "$UI_C_DIM" "$_ucr_lp" "$UI_C_RESET"
        if [ -n "$_ucr_vstyle" ]; then
            printf '%s%s%s' "$_ucr_vstyle" "$_ucr_value" "$UI_C_RESET"
        else
            printf '%s' "$_ucr_value"
        fi
        printf '%s ' "$_ucr_spaces"
        printf '%s%s%s\n' "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET"
    else
        printf '%s %s%s%s %s\n' "$UI_G_V" "$_ucr_lp" "$_ucr_value" "$_ucr_spaces" "$UI_G_V"
    fi
}

ui_card_wrap() {
    _ucw_label=${1:-}
    _ucw_value=${2:-}
    _ucw_style=${3:-}
    _ucw_label=$(ui_sanitize "$_ucw_label")
    _ucw_value=$(ui_sanitize "$_ucw_value")
    if [ "$UI_CARD_COMPACT" = 1 ]; then
        _ucw_lw=11
        _ucw_label=$(ui_truncate "$_ucw_label" "$_ucw_lw")
        _ucw_prefix="  $(ui_pad "$_ucw_label" "$_ucw_lw"): "
        _ucw_avail=$((UI_WIDTH - 14))
        if [ "$_ucw_avail" -lt 1 ]; then _ucw_avail=1; fi
        _ucw_chunks=$(ui_wrap "$_ucw_value" "$_ucw_avail")
        _ucw_rest="$_ucw_chunks"
        _ucw_first=1
        while [ -n "$_ucw_rest" ]; do
            case "$_ucw_rest" in
                *"
"*) _ucw_line=${_ucw_rest%%"
"*}; _ucw_rest=${_ucw_rest#*"
"} ;;
                *) _ucw_line=$_ucw_rest; _ucw_rest="" ;;
            esac
            if [ "$_ucw_first" = 1 ]; then
                printf '%s%s\n' "$_ucw_prefix" "$_ucw_line"
                _ucw_first=0
            else
                printf '  %s%s\n' "$(ui_repeat ' ' "$_ucw_lw")" "  $_ucw_line"
            fi
        done
        return 0
    fi
    _ucw_lw=$UI_CARD_LABEL_WIDTH
    _ucw_vw=$((UI_CARD_CONTENT - _ucw_lw))
    if [ "$_ucw_vw" -lt 1 ]; then _ucw_vw=1; fi
    _ucw_label=$(ui_truncate "$_ucw_label" "$((_ucw_lw - 1))")
    _ucw_lp=$(ui_pad "$_ucw_label" "$_ucw_lw")
    _ucw_chunks=$(ui_wrap "$_ucw_value" "$_ucw_vw")
    _ucw_rest="$_ucw_chunks"
    _ucw_first=1
    while [ -n "$_ucw_rest" ]; do
        case "$_ucw_rest" in
            *"
"*) _ucw_line=${_ucw_rest%%"
"*}; _ucw_rest=${_ucw_rest#*"
"} ;;
            *) _ucw_line=$_ucw_rest; _ucw_rest="" ;;
        esac
        if [ "$_ucw_first" = 1 ]; then
            _ucw_lfield=$_ucw_lp
            _ucw_first=0
        else
            _ucw_lfield=$(ui_repeat ' ' "$_ucw_lw")
        fi
        _ucw_pad=$(ui_pad "$_ucw_line" "$_ucw_vw")
        if [ "$UI_COLOR" = 1 ]; then
            printf '%s%s%s ' "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET"
            printf '%s%s%s' "$UI_C_DIM" "$_ucw_lfield" "$UI_C_RESET"
            printf '%s ' "$_ucw_pad"
            printf '%s%s%s\n' "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET"
        else
            printf '%s %s%s %s\n' "$UI_G_V" "$_ucw_lfield" "$_ucw_pad" "$UI_G_V"
        fi
    done
}

ui_card_text() {
    _uct_text=${1:-}
    _uct_style=${2:-}
    _uct_text=$(ui_sanitize "$_uct_text")
    if [ "$UI_CARD_COMPACT" = 1 ]; then
        _uct_avail=$((UI_WIDTH - 2))
        if [ "$_uct_avail" -lt 1 ]; then _uct_avail=1; fi
        _uct_chunks=$(ui_wrap "$_uct_text" "$_uct_avail")
        _uct_rest="$_uct_chunks"
        while [ -n "$_uct_rest" ]; do
            case "$_uct_rest" in
                *"
"*) _uct_line=${_uct_rest%%"
"*}; _uct_rest=${_uct_rest#*"
"} ;;
                *) _uct_line=$_uct_rest; _uct_rest="" ;;
            esac
            printf '  %s\n' "$_uct_line"
        done
        return 0
    fi
    _uct_chunks=$(ui_wrap "$_uct_text" "$UI_CARD_CONTENT")
    _uct_rest="$_uct_chunks"
    while [ -n "$_uct_rest" ]; do
        case "$_uct_rest" in
            *"
"*) _uct_line=${_uct_rest%%"
"*}; _uct_rest=${_uct_rest#*"
"} ;;
            *) _uct_line=$_uct_rest; _uct_rest="" ;;
        esac
        _uct_pad=$(ui_pad "$_uct_line" "$UI_CARD_CONTENT")
        if [ "$UI_COLOR" = 1 ]; then
            ui_style "$_uct_style"
            _uct_p="${UI_STYLE}${_uct_pad}${UI_C_RESET}"
            printf '%s%s%s ' "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET"
            printf '%s' "$_uct_p"
            printf ' %s%s%s\n' "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET"
        else
            printf '%s %s %s\n' "$UI_G_V" "$_uct_pad" "$UI_G_V"
        fi
    done
}

# Internal: prints a raw pre-formatted list row inside a card (41 cols max).
ui_card_list_row() {
    _uclr_text=${1:-}
    _uclr_style=${2:-}
    _uclr_text=$(ui_sanitize "$_uclr_text")
    if [ "$UI_CARD_COMPACT" = 1 ]; then
        _uclr_avail=$((UI_WIDTH - 2))
        if [ "$_uclr_avail" -lt 1 ]; then _uclr_avail=1; fi
        _uclr_text=$(ui_truncate "$_uclr_text" "$_uclr_avail")
        printf '  %s\n' "$_uclr_text"
        return 0
    fi
    _uclr_text=$(ui_truncate "$_uclr_text" "$UI_CARD_CONTENT")
    _uclr_pad=$(ui_pad "$_uclr_text" "$UI_CARD_CONTENT")
    if [ "$UI_COLOR" = 1 ]; then
        ui_style "$_uclr_style"
        _uclr_p="${UI_STYLE}${_uclr_pad}${UI_C_RESET}"
        printf '%s%s%s %s %s%s%s\n' "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET" "$_uclr_p" "$UI_C_DIM" "$UI_G_V" "$UI_C_RESET"
    else
        printf '%s %s %s\n' "$UI_G_V" "$_uclr_pad" "$UI_G_V"
    fi
}

# ---------------------------------------------------------------------------
# Messages, lists, prompts, progress
# ---------------------------------------------------------------------------

ui_message_ok() {
    _umo_text=$(ui_sanitize "${1:-}")
    if [ "$UI_COLOR" = 1 ]; then
        printf '  %s%s%s %s\n' "$UI_C_OK" "$UI_G_OK" "$UI_C_RESET" "$_umo_text"
    else
        printf '  %s %s\n' "$UI_G_OK" "$_umo_text"
    fi
}

ui_message_warn() {
    _umw_text=$(ui_sanitize "${1:-}")
    if [ "$UI_COLOR" = 1 ]; then
        printf '  %s%s%s %s\n' "$UI_C_WARN" "$UI_G_WARN" "$UI_C_RESET" "$_umw_text"
    else
        printf '  %s %s\n' "$UI_G_WARN" "$_umw_text"
    fi
}

ui_message_error() {
    _ume_text=$(ui_sanitize "${1:-}")
    if [ "$UI_COLOR" = 1 ]; then
        printf '  %s%s%s %s\n' "$UI_C_ERROR" "$UI_G_FAIL" "$UI_C_RESET" "$_ume_text"
    else
        printf '  %s %s\n' "$UI_G_FAIL" "$_ume_text"
    fi
}

ui_message_info() {
    _umi_text=$(ui_sanitize "${1:-}")
    printf '  %s %s\n' "$UI_G_INFO" "$_umi_text"
}

ui_menu_item() {
    _umi_num=${1:-}
    _umi_label=$(ui_sanitize "${2:-}")
    _umi_detail=${3:-}
    if [ "$UI_COLOR" = 1 ]; then
        printf '  %s%s%s  %s' "$UI_C_ACCENT" "$_umi_num" "$UI_C_RESET" "$_umi_label"
    else
        printf '  %s  %s' "$_umi_num" "$_umi_label"
    fi
    if [ -n "$_umi_detail" ]; then
        _umi_detail=$(ui_sanitize "$_umi_detail")
        if [ "$UI_COLOR" = 1 ]; then
            printf '  %s%s%s' "$UI_C_DIM" "$_umi_detail" "$UI_C_RESET"
        else
            printf '  %s' "$_umi_detail"
        fi
    fi
    printf '\n'
}

ui_list_item() {
    _uli_num=$(ui_sanitize "${1:-}")
    _uli_label=$(ui_sanitize "${2:-}")
    _uli_value=$(ui_sanitize "${3:-}")
    if [ "$UI_COLOR" = 1 ]; then
        printf '  %s%s%s  %s%s%s %s\n' "$UI_C_ACCENT" "$_uli_num" "$UI_C_RESET" "" "$_uli_label" "$UI_C_DIM" "$_uli_value"
    else
        printf '  %s  %s  %s\n' "$_uli_num" "$_uli_label" "$_uli_value"
    fi
}

ui_prompt_line() {
    _upl_prompt=$(ui_sanitize "${1:-}")
    if [ "$UI_COLOR" = 1 ]; then
        printf '  %s%s%s %s ' "$UI_C_ACCENT" "$UI_G_ARROW" "$UI_C_RESET" "$_upl_prompt"
    else
        printf '  %s %s ' "$UI_G_ARROW" "$_upl_prompt"
    fi
}

ui_confirm_yes() {
    _ucy_question=$(ui_sanitize "${1:-}")
    if [ "$UI_COLOR" = 1 ]; then
        printf '%s%s%s ' "$UI_C_WARN" "$_ucy_question" "$UI_C_RESET" >&4
    else
        printf '%s ' "$_ucy_question" >&4
    fi
    _ucy_reply=""
    if ! IFS= read -r _ucy_reply <&3; then
        printf '\n' >&4 2>/dev/null || true
        return 1
    fi
    printf '\n' >&4 2>/dev/null || true
    _ucy_reply=${_ucy_reply%"$CR"}
    [ "$_ucy_reply" = "yes" ]
}

ui_confirm_yn() {
    _ucyn_question=$(ui_sanitize "${1:-}")
    if [ "$UI_COLOR" = 1 ]; then
        printf '%s%s%s ' "$UI_C_WARN" "$_ucyn_question" "$UI_C_RESET" >&4
    else
        printf '%s ' "$_ucyn_question" >&4
    fi
    _ucyn_reply=""
    if ! IFS= read -r _ucyn_reply <&3; then
        printf '\n' >&4 2>/dev/null || true
        return 1
    fi
    printf '\n' >&4 2>/dev/null || true
    _ucyn_reply=${_ucyn_reply%"$CR"}
    case "$_ucyn_reply" in
        y|Y|yes|YES|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

ui_progress_bar() {
    _upb_done=${1:-0}
    _upb_total=${2:-0}
    _upb_width=${3:-24}
    case "$_upb_done" in ''|*[!0-9]*) _upb_done=0 ;; esac
    case "$_upb_total" in ''|*[!0-9]*|0) _upb_total=1 ;; esac
    case "$_upb_width" in ''|*[!0-9]*|0) _upb_width=24 ;; esac
    if [ "$_upb_done" -gt "$_upb_total" ]; then _upb_done=$_upb_total; fi
    _upb_fill=$((_upb_width * _upb_done / _upb_total))
    _upb_rest=$((_upb_width - _upb_fill))
    _upb_done_str=$(ui_repeat "$UI_G_BAR_DONE" "$_upb_fill")
    _upb_rest_str=$(ui_repeat "$UI_G_BAR_REST" "$_upb_rest")
    if [ "$UI_COLOR" = 1 ]; then
        printf '[%s%s%s%s%s]' "$UI_C_ACCENT" "$_upb_done_str" "$UI_C_DIM" "$_upb_rest_str" "$UI_C_RESET"
    else
        printf '[%s%s]' "$_upb_done_str" "$_upb_rest_str"
    fi
}

# ---------------------------------------------------------------------------
# Value formatters
# ---------------------------------------------------------------------------

ui_format_uptime() {
    _ufu_s=${1:-}
    case "$_ufu_s" in ''|*[!0-9]*) printf '%s' "$UI_G_EMDASH"; return 0 ;; esac
    _ufu_h=$((_ufu_s / 3600))
    _ufu_m=$(((_ufu_s % 3600) / 60))
    _ufu_sec=$((_ufu_s % 60))
    if [ "$_ufu_h" -gt 0 ]; then
        printf '%sh %02dm %02ds' "$_ufu_h" "$_ufu_m" "$_ufu_sec"
    elif [ "$_ufu_m" -gt 0 ]; then
        printf '%dm %02ds' "$_ufu_m" "$_ufu_sec"
    else
        printf '%ds' "$_ufu_sec"
    fi
}

ui_format_mib() {
    _ufm_kb=${1:-}
    case "$_ufm_kb" in ''|*[!0-9]*) printf '%s' "$UI_G_EMDASH"; return 0 ;; esac
    LC_ALL=C awk -v kb="$_ufm_kb" 'BEGIN { printf "%.1f MiB", kb / 1024 }' </dev/null
}

ui_format_bytes() {
    _ufb_b=${1:-}
    case "$_ufb_b" in ''|*[!0-9]*) printf '%s' "$UI_G_EMDASH"; return 0 ;; esac
    if [ "$_ufb_b" -lt 1024 ]; then
        printf '%s B' "$_ufb_b"
    elif [ "$_ufb_b" -lt 1048576 ]; then
        LC_ALL=C awk -v b="$_ufb_b" 'BEGIN { printf "%.1f KiB", b / 1024 }' </dev/null
    else
        LC_ALL=C awk -v b="$_ufb_b" 'BEGIN { printf "%.1f MiB", b / 1048576 }' </dev/null
    fi
}

# shellcheck disable=SC2034  # UI_MSG is the public output of ui_t/ui_tf
# English (default) and optional Russian strings. No gettext/locale runtime.
# All machine-readable output remains English and lives outside this catalog.

UI_MSG=""

ui_t_en() {
    case "$1" in
        # Generic labels
        status) UI_MSG="Status" ;;
        region) UI_MSG="Region" ;;
        server_region) UI_MSG="Server region" ;;
        active_tunnels) UI_MSG="Active tunnels" ;;
        region_pool) UI_MSG="Region pool" ;;
        services) UI_MSG="Services" ;;
        exit_ip) UI_MSG="Exit IP" ;;
        socks5) UI_MSG="SOCKS5" ;;
        uptime) UI_MSG="Uptime" ;;
        memory_rss) UI_MSG="Memory RSS" ;;
        watchdog) UI_MSG="Watchdog" ;;
        reason) UI_MSG="Reason" ;;
        action) UI_MSG="Action" ;;
        request) UI_MSG="Requested" ;;
        actual_exit) UI_MSG="Actual exit" ;;
        mode) UI_MSG="Mode" ;;
        confirmed) UI_MSG="Confirmed" ;;
        key) UI_MSG="Key" ;;
        current) UI_MSG="Current" ;;
        allowed) UI_MSG="Allowed" ;;
        default) UI_MSG="Default" ;;
        applies) UI_MSG="Applies" ;;
        result) UI_MSG="Result" ;;
        state) UI_MSG="State" ;;
        generation) UI_MSG="Generation" ;;
        checked) UI_MSG="Checked" ;;
        path) UI_MSG="Path" ;;
        target) UI_MSG="Target" ;;
        phase) UI_MSG="Phase" ;;
        https_ttfb) UI_MSG="HTTPS TTFB" ;;
        download) UI_MSG="Download" ;;
        throughput) UI_MSG="Throughput" ;;
        installed) UI_MSG="Installed" ;;
        latest) UI_MSG="Latest" ;;
        rollback) UI_MSG="Rollback" ;;
        service) UI_MSG="Service" ;;
        install) UI_MSG="Install" ;;
        output) UI_MSG="Output" ;;
        privacy) UI_MSG="Privacy" ;;
        upload) UI_MSG="Upload" ;;
        summary) UI_MSG="Summary" ;;
        verdict) UI_MSG="Verdict" ;;
        detail) UI_MSG="Detail" ;;
        note) UI_MSG="Note" ;;
        mechanism) UI_MSG="Mechanism" ;;
        memory_limit) UI_MSG="Memory limit" ;;
        http_proxy) UI_MSG="HTTP proxy" ;;
        ssh_window) UI_MSG="SSH window" ;;
        installing) UI_MSG="Installing" ;;
        stage) UI_MSG="Stage" ;;
        progress) UI_MSG="Progress" ;;
        target_version) UI_MSG="Target" ;;
        current_version) UI_MSG="Current" ;;
        # Connector words
        enabled) UI_MSG="Enabled" ;;
        disabled) UI_MSG="Disabled" ;;
        automatic) UI_MSG="Automatic" ;;
        manual) UI_MSG="Manual" ;;
        not_verified) UI_MSG="Not verified" ;;
        not_available) UI_MSG="Not available" ;;
        not_checked) UI_MSG="Not checked" ;;
        up_to_date) UI_MSG="Up to date" ;;
        local_file_only) UI_MSG="Local file only" ;;
        privacy_masked) UI_MSG="IPs, MAC, tokens masked" ;;
        never) UI_MSG="Never" ;;
        active) UI_MSG="Active" ;;
        inactive) UI_MSG="Inactive" ;;
        idle) UI_MSG="Idle" ;;
        cron_mode) UI_MSG="Cron" ;;
        restart_if_running) UI_MSG="Restart if running" ;;
        restart_service) UI_MSG="Restart service" ;;
        will_stop) UI_MSG="running (will stop)" ;;
        fixed) UI_MSG="fixed" ;;
        off) UI_MSG="off" ;;
        on) UI_MSG="on" ;;
        back) UI_MSG="Back" ;;
        exit_word) UI_MSG="Exit" ;;
        # Main header
        product) UI_MSG="psiphon-keenetic" ;;
        # States
        st_stopped) UI_MSG="Stopped" ;;
        st_connecting) UI_MSG="Connecting" ;;
        st_connected) UI_MSG="Connected" ;;
        st_reconnecting) UI_MSG="Reconnecting" ;;
        st_backoff) UI_MSG="Waiting to retry" ;;
        st_upstream_down) UI_MSG="Network unavailable" ;;
        st_local_error) UI_MSG="Local error" ;;
        st_unknown) UI_MSG="Unverified" ;;
        # Watchdog
        wd_active) UI_MSG="Active" ;;
        wd_cron) UI_MSG="Cron" ;;
        wd_inactive) UI_MSG="Inactive" ;;
        wd_idle) UI_MSG="Idle" ;;
        wd_disabled) UI_MSG="Disabled" ;;
        # Main menu
        menu_connection) UI_MSG="Connection" ;;
        menu_settings) UI_MSG="Settings" ;;
        menu_diagnostics) UI_MSG="Diagnostics" ;;
        menu_update) UI_MSG="Update" ;;
        menu_uninstall) UI_MSG="Uninstall" ;;
        menu_exit) UI_MSG="Exit" ;;
        # Connection menu
        conn_start) UI_MSG="Start" ;;
        conn_stop) UI_MSG="Stop" ;;
        conn_reconnect) UI_MSG="Reconnect" ;;
        conn_select_region) UI_MSG="Select region" ;;
        conn_back) UI_MSG="Back" ;;
        # Settings menu
        settings_proxy) UI_MSG="Proxy settings" ;;
        settings_watchdog) UI_MSG="Watchdog" ;;
        settings_memory) UI_MSG="Memory settings" ;;
        settings_autostart) UI_MSG="Autostart" ;;
        settings_export) UI_MSG="Export configuration" ;;
        settings_ndm) UI_MSG="Keenetic NDM Proxy (experimental)" ;;
        title_ndm) UI_MSG="Keenetic NDM Proxy (experimental)" ;;
        ndm_setup) UI_MSG="Create / update NDM Proxy interface" ;;
        ndm_remove) UI_MSG="Remove NDM Proxy interface" ;;
        settings_back) UI_MSG="Back" ;;
        # Diagnostics menu
        diag_check) UI_MSG="Connection check" ;;
        diag_speedtest) UI_MSG="Speed test" ;;
        diag_logs) UI_MSG="Logs" ;;
        diag_doctor) UI_MSG="System diagnostics" ;;
        diag_report) UI_MSG="Export diagnostic report" ;;
        diag_back) UI_MSG="Back" ;;
        # Update menu
        update_check) UI_MSG="Check for updates" ;;
        update_install) UI_MSG="Install update" ;;
        update_rollback) UI_MSG="Rollback" ;;
        update_back) UI_MSG="Back" ;;
        # Uninstall menu
        uninstall_keep) UI_MSG="Keep configuration" ;;
        uninstall_complete) UI_MSG="Complete uninstall" ;;
        uninstall_back) UI_MSG="Back" ;;
        uninstall_keep_label) UI_MSG="Keep" ;;
        uninstall_remove_label) UI_MSG="Remove" ;;
        uninstall_keep_remove_short) UI_MSG="binaries, links, init script, generated config, logs, runtime" ;;
        uninstall_complete_remove_short) UI_MSG="everything, including settings and Psiphon data" ;;
        uninstall_keep_line1) UI_MSG="/opt/etc/psiphon/settings.conf" ;;
        uninstall_keep_line2) UI_MSG="/opt/var/lib/psiphon/data/" ;;
        # Prompts and hints
        prompt_select_action) UI_MSG="Select action:" ;;
        prompt_select_setting) UI_MSG="Select setting:" ;;
        prompt_select_log) UI_MSG="Select log:" ;;
        prompt_select_size) UI_MSG="Select test size:" ;;
        prompt_select_format) UI_MSG="Select format:" ;;
        prompt_region) UI_MSG="Select action or type a country code:" ;;
        prompt_new_value) UI_MSG="New value (blank to cancel):" ;;
        prompt_press_enter) UI_MSG="Press Enter to continue…" ;;
        prompt_press_enter_return) UI_MSG="Press Enter to return…" ;;
        prompt_press_enter_exit) UI_MSG="Press Enter to exit; re-run psiphon to load the installed version." ;;
        prompt_confirm_yes) UI_MSG="Type 'yes' to continue:" ;;
        prompt_continue_yn) UI_MSG="Continue anyway? [y/N]:" ;;
        prompt_restart_apply) UI_MSG="Restart service now to apply? [y/N]:" ;;
        hint_connecting) UI_MSG="Cold starts can take 30–90 s on restrictive networks." ;;
        hint_auto_regions) UI_MSG="Automatic mode lets Psiphon Core choose the exit region." ;;
        hint_edited_press) UI_MSG="Press Enter to edit, or choose a menu item." ;;
        hint_live_logs) UI_MSG="Ctrl+C to return" ;;
        hint_cancel) UI_MSG="Ctrl+C to cancel" ;;
        hint_clear_deny_regions) UI_MSG="Type 'clear' to remove all blocked regions." ;;
        hint_not_uploaded) UI_MSG="Not uploaded to any service." ;;
        # Settings labels
        cfg_SOCKS_PORT) UI_MSG="SOCKS5 port" ;;
        cfg_HTTP_ENABLED) UI_MSG="HTTP proxy" ;;
        cfg_HTTP_PORT) UI_MSG="HTTP port" ;;
        cfg_SSH_CHANNEL_WINDOW) UI_MSG="SSH channel window" ;;
        cfg_TUNNEL_POOL_SIZE) UI_MSG="Tunnel pool size" ;;
        cfg_POOL_PROBE_SAMPLES) UI_MSG="Pool probe samples" ;;
        cfg_PROBE_ENGINE) UI_MSG="Probe engine" ;;
        cfg_PROBE_TLS_PROFILE) UI_MSG="Probe TLS profile" ;;
        cfg_GOMEMLIMIT) UI_MSG="Memory limit (GOMEMLIMIT)" ;;
        cfg_WATCHDOG_ENABLED) UI_MSG="Enabled" ;;
        cfg_WATCHDOG_MODE) UI_MSG="Mode" ;;
        cfg_WATCHDOG_PROFILE) UI_MSG="Profile" ;;
        cfg_CHECK_INTERVAL_SEC) UI_MSG="Check interval" ;;
        cfg_RETRY_INTERVAL_SEC) UI_MSG="Retry interval" ;;
        cfg_STARTUP_GRACE_SEC) UI_MSG="Startup grace" ;;
        cfg_DENY_REGIONS) UI_MSG="Deny regions" ;;
        cfg_REGION_POOL) UI_MSG="Region pool" ;;
        cfg_REGION_POOL_FALLBACK_AUTO) UI_MSG="Pool auto fallback" ;;
        cfg_PROTOCOL_POLICY) UI_MSG="Protocol policy" ;;
        cfg_DISABLE_TACTICS) UI_MSG="Disable tactics" ;;
        cfg_DPI_PROTECTION) UI_MSG="DPI protection" ;;
        dpi_default) UI_MSG="Default" ;;
        dpi_experimental) UI_MSG="Experimental" ;;
        cfg_FAIL_THRESHOLD) UI_MSG="Fail threshold" ;;
        cfg_TURBO_MODE) UI_MSG="Turbo mode" ;;
        cfg_BULK_TEST_MB) UI_MSG="Bulk test size" ;;
        cfg_MIN_THROUGHPUT_KBPS) UI_MSG="Min throughput" ;;
        cfg_STABLE_CHECK_INTERVAL_SEC) UI_MSG="Stable interval" ;;
        cfg_GOOGLE_CHECK_INTERVAL_SEC) UI_MSG="Google interval" ;;
        cfg_CHECK_YOUTUBE) UI_MSG="Check YouTube" ;;
        cfg_YOUTUBE_CHECK_INTERVAL_SEC) UI_MSG="YouTube interval" ;;
        cfg_SEEK_GL_RU) UI_MSG="Seek GL=RU" ;;
        cfg_CHECK_GEMINI) UI_MSG="Check Gemini" ;;
        cfg_GEMINI_CHECK_INTERVAL_SEC) UI_MSG="Gemini interval" ;;
        cfg_CHECK_AISTUDIO) UI_MSG="Check AI Studio" ;;
        cfg_AISTUDIO_CHECK_INTERVAL_SEC) UI_MSG="AI Studio interval" ;;
        cfg_CHECK_CUSTOM) UI_MSG="Check Custom" ;;
        cfg_CUSTOM_CHECK_URL) UI_MSG="Custom URL" ;;
        cfg_CUSTOM_CHECK_ROTATE) UI_MSG="Custom rotate" ;;
        cfg_ROTATE_TIMEOUT_SEC) UI_MSG="Rotate timeout" ;;
        cfg_TUNNEL_READY_TIMEOUT_SEC) UI_MSG="Ready timeout" ;;
        cfg_POST_ROTATE_POLL_SEC) UI_MSG="Post-rotate poll" ;;
        cfg_MAX_IMMEDIATE_ROTATIONS) UI_MSG="Max immediate rot." ;;
        cfg_MAX_ROTATIONS_PER_HOUR) UI_MSG="Max rotations/hour" ;;
        cfg_LOG_MAX_KB) UI_MSG="Max log size" ;;
        cfg_LOG_KEEP_KB) UI_MSG="Kept log tail" ;;
        cfg_AUTOSTART_ENABLED) UI_MSG="Autostart at boot" ;;
        cfg_EGRESS_REGION) UI_MSG="Exit region" ;;
        # Editor descriptions / effects
        effect_restart_service) UI_MSG="Restart service" ;;
        effect_watchdog_immediate) UI_MSG="Applied immediately" ;;
        effect_next_check) UI_MSG="Next watchdog check" ;;
        effect_next_rotation) UI_MSG="Next log rotation" ;;
        effect_boot_only) UI_MSG="Next boot only" ;;
        effect_none) UI_MSG="No restart needed" ;;
        bulk_test_warning) UI_MSG="Enabling bulk test size adds periodic speed tests to watchdog checks." ;;
        autostart_mechanism) UI_MSG="Entware rc.unslung" ;;
        autostart_note) UI_MSG="Executable S99psiphon is started by /opt/etc/init.d/rc.unslung at boot. Manual start is always available." ;;
        autostart_enable) UI_MSG="Enable autostart" ;;
        autostart_disable) UI_MSG="Disable autostart" ;;
        memory_gogc) UI_MSG="50 (fixed)" ;;
        rss) UI_MSG="RSS" ;;
        # Region
        region_auto) UI_MSG="Auto" ;;
        region_automatic_mode) UI_MSG="Automatic mode" ;;
        region_enter_code) UI_MSG="Enter country code…" ;;
        region_not_reported) UI_MSG="Not reported yet. Availability of a country cannot be confirmed." ;;
        region_not_reported_short) UI_MSG="Not reported yet" ;;
        region_stale) UI_MSG="Region list is stale (from an earlier connection). Availability cannot be confirmed." ;;
        region_loading) UI_MSG="Loading confirmed regions…" ;;
        region_requested_prefix) UI_MSG="Requested" ;;
        region_saved_label) UI_MSG="Saved" ;;
        region_result_running) UI_MSG="New connection requested. Actual exit region and IP depend on the server selected by Psiphon Core and are verified by a fresh connection check." ;;
        region_result_stopped) UI_MSG="Region saved; applies on next start." ;;
        region_title) UI_MSG="Region" ;;
        # Export
        export_socks5) UI_MSG="SOCKS5 URI" ;;
        export_http) UI_MSG="HTTP proxy URI" ;;
        export_singbox) UI_MSG="sing-box outbound" ;;
        export_xray) UI_MSG="Xray outbound" ;;
        export_save) UI_MSG="Save to file…" ;;
        export_back) UI_MSG="Back" ;;
        export_title) UI_MSG="Export configuration" ;;
        export_http_disabled) UI_MSG="HTTP proxy is disabled (HTTP_ENABLED=0)." ;;
        export_save_prompt) UI_MSG="Save to file:" ;;
        # Diagnostics / check
        check_title) UI_MSG="Connection check" ;;
        check_verified) UI_MSG="Verified" ;;
        check_failed) UI_MSG="Failed" ;;
        check_busy) UI_MSG="Busy — try again" ;;
        check_connecting) UI_MSG="Connecting" ;;
        check_waiting) UI_MSG="Waiting to retry" ;;
        doctor_title) UI_MSG="System diagnostics" ;;
        doctor_healthy) UI_MSG="Healthy" ;;
        doctor_attention) UI_MSG="Needs attention" ;;
        doctor_ok) UI_MSG="OK" ;;
        doctor_warn) UI_MSG="WARN" ;;
        doctor_fail) UI_MSG="FAIL" ;;
        # Speed test
        speedtest_title) UI_MSG="Speed test" ;;
        speedtest_path_value) UI_MSG="HTTPS via SOCKS5" ;;
        speedtest_measuring) UI_MSG="Measuring HTTPS TTFB via SOCKS5…" ;;
        speedtest_latency_phase) UI_MSG="HTTPS latency" ;;
        speedtest_download_phase) UI_MSG="HTTPS download" ;;
        speedtest_completed) UI_MSG="Completed" ;;
        speedtest_cancelled) UI_MSG="Cancelled" ;;
        speedtest_failed) UI_MSG="Failed" ;;
        speedtest_cancel_note) UI_MSG="Interrupted by user; no result recorded." ;;
        speedtest_requires) UI_MSG="Speed test requires a connected tunnel and loopback SOCKS5 listener." ;;
        speedtest_check_action) UI_MSG="Start connection or run Connection check (1)" ;;
        speedtest_downloading_prefix) UI_MSG="Downloading" ;;
        speedtest_current_state) UI_MSG="Current state" ;;
        # Logs
        logs_title) UI_MSG="Logs" ;;
        log_client) UI_MSG="Client log (client.log)" ;;
        log_supervisor) UI_MSG="Supervisor log (supervisor.log)" ;;
        log_watchdog) UI_MSG="Watchdog log (watchdog.log)" ;;
        log_back) UI_MSG="Back" ;;
        log_live_suffix) UI_MSG="live" ;;
        # Report
        report_title) UI_MSG="Diagnostic report" ;;
        report_path_prompt) UI_MSG="Path" ;;
        report_saved_prefix) UI_MSG="Report saved locally:" ;;
        # Update
        update_title) UI_MSG="Update" ;;
        update_channel) UI_MSG="GitHub releases" ;;
        update_check_failed) UI_MSG="Could not check for updates:" ;;
        update_installing_prefix) UI_MSG="Installing update" ;;
        update_stage_downloading) UI_MSG="Downloading archive…" ;;
        update_complete) UI_MSG="Update complete" ;;
        update_interrupted) UI_MSG="Update interrupted. Recovery will run on the next install/start." ;;
        update_no_rollback) UI_MSG="No previous version available for rollback." ;;
        update_rollback_title) UI_MSG="Rollback" ;;
        update_rollback_failed) UI_MSG="Rollback failed:" ;;
        # Uninstall
        uninstall_title) UI_MSG="Uninstall" ;;
        uninstall_confirm_keep) UI_MSG="Uninstall psiphon-keenetic and keep configuration?" ;;
        uninstall_confirm_complete) UI_MSG="Permanently remove psiphon-keenetic and ALL settings/data?" ;;
        uninstall_removed_label) UI_MSG="Removed:" ;;
        uninstall_kept_label) UI_MSG="Kept:" ;;
        uninstall_cancelled) UI_MSG="Uninstall cancelled." ;;
        uninstall_failed) UI_MSG="Uninstall failed:" ;;
        uninstall_done_keep) UI_MSG="Uninstalled psiphon-keenetic (kept settings and data)" ;;
        uninstall_done_complete) UI_MSG="Uninstalled psiphon-keenetic" ;;
        # Action results/errors
        act_service_title) UI_MSG="Service" ;;
        act_start_requested) UI_MSG="Start requested" ;;
        act_stopped) UI_MSG="Stopped" ;;
        act_start_note) UI_MSG="Startup can take 30–90 seconds. Re-check with Connection check." ;;
        act_reconnect_title) UI_MSG="Reconnect" ;;
        act_new_client) UI_MSG="New client started" ;;
        act_reconnect_note) UI_MSG="The tunnel connects in the background. Exit IP is not guaranteed to change; verify with Connection check." ;;
        act_failed_title) UI_MSG="Operation failed" ;;
        act_wait_try) UI_MSG="Wait and try again" ;;
        msg_requires_root) UI_MSG="This action requires root privileges. Run as root." ;;
        msg_invalid_choice_prefix) UI_MSG="Invalid choice" ;;
        msg_invalid_choice_hint) UI_MSG="Enter a menu number or b/0." ;;
        msg_service_stopped_start_first) UI_MSG="Service is stopped. Start it first." ;;
        msg_regions_unconfirmed) UI_MSG="is not in the list confirmed by Psiphon Core." ;;
        msg_availability_not_guaranteed) UI_MSG="Availability is not guaranteed." ;;
        msg_cancelled) UI_MSG="Cancelled." ;;
        msg_saved) UI_MSG="Saved" ;;
        msg_set_prefix) UI_MSG="set to" ;;
        msg_no_previous_rollback) UI_MSG="No previous version available for rollback." ;;
        msg_press_enter_return) UI_MSG="Press Enter to return…" ;;
        msg_restart_required) UI_MSG="Restart service now to apply? [y/N]:" ;;
        msg_unexpected_eof) UI_MSG="Input closed; exiting." ;;
        msg_backend_error) UI_MSG="Backend command failed:" ;;
        msg_backend_no_data) UI_MSG="Could not read service state." ;;
        msg_retry_hint) UI_MSG="Check logs or run System diagnostics." ;;
        # Plain/readonly strings
        title_region) UI_MSG="Region" ;;
        title_service) UI_MSG="Service" ;;
        title_connection) UI_MSG="Connection" ;;
        title_system) UI_MSG="System" ;;
        title_diagnostics) UI_MSG="Diagnostics" ;;
        title_settings) UI_MSG="Settings" ;;
        title_proxy) UI_MSG="Proxy settings" ;;
        title_memory) UI_MSG="Memory settings" ;;
        title_autostart) UI_MSG="Autostart" ;;
        title_watchdog) UI_MSG="Watchdog" ;;
        title_speedtest) UI_MSG="Speed test" ;;
        title_export) UI_MSG="Export configuration" ;;
        title_update_done) UI_MSG="Update complete" ;;
        title_operation_failed) UI_MSG="Operation failed" ;;
        listener) UI_MSG="Listener" ;;
        last_check) UI_MSG="Last check" ;;
        save_path) UI_MSG="Save to file:" ;;
        overwrite_confirm) UI_MSG="File exists. Overwrite? [y/N]:" ;;
        path_required) UI_MSG="A file path is required." ;;
        file_saved) UI_MSG="Saved" ;;
        file_save_failed) UI_MSG="Could not write file:" ;;
        err_client_exit) UI_MSG="Psiphon client exited" ;;
        err_dns) UI_MSG="DNS resolution failed" ;;
        err_conn_failed) UI_MSG="Connection failed" ;;
        err_timeout) UI_MSG="Connection timed out" ;;
        err_tls) UI_MSG="TLS error" ;;
        err_upstream) UI_MSG="Upstream network unavailable" ;;
        err_listener) UI_MSG="Local proxy listener unavailable" ;;
        err_tunnel) UI_MSG="Tunnel check failed" ;;
        err_slow) UI_MSG="Tunnel too slow" ;;
        err_not_ready) UI_MSG="New connection not ready" ;;
        err_generic) UI_MSG="Connection check failed" ;;
        err_service) UI_MSG="Service operation failed" ;;
        act_run_conn_check) UI_MSG="Run Connection check (3)" ;;
        act_check_wan) UI_MSG="Check router WAN connection; run Diagnostics (3)" ;;
        act_check_dns) UI_MSG="Check WAN/DNS; run System diagnostics (4)" ;;
        act_retry) UI_MSG="Wait and retry, or choose Reconnect" ;;
        act_run_diag) UI_MSG="Run System diagnostics (4)" ;;
        act_run_logs) UI_MSG="Check Logs (3) or System diagnostics (4)" ;;
        act_reconnect) UI_MSG="Reconnect or run Speed test (2)" ;;
        act_check_tunnel) UI_MSG="Run Connection check (1) or Logs (3)" ;;
        act_start_conn) UI_MSG="Start connection or run Connection check (1)" ;;
        act_check_settings) UI_MSG="Check settings in Settings (2)" ;;
        act_fix_value) UI_MSG="Enter a valid value or go back" ;;
        act_try_again) UI_MSG="Wait and try again" ;;
        rollback_available_prefix) UI_MSG="Available" ;;
        unavailable_hint) UI_MSG="No result recorded." ;;
        setup_title) UI_MSG="Setup" ;;
        install_step1) UI_MSG="Step 1/4: Exit region" ;;
        install_step2) UI_MSG="Step 2/4: Local SOCKS5 port" ;;
        install_step3) UI_MSG="Step 3/4: Local HTTP proxy" ;;
        install_step4) UI_MSG="Step 4/4: Watchdog" ;;
        uninstall_removes_all) UI_MSG="Removes all binaries, config, settings, Psiphon data, logs and runtime files." ;;
        uninstall_irreversible) UI_MSG="The operation is not reversible." ;;
        menu_sep) UI_MSG="›" ;;
        latest_error) UI_MSG="Check failed" ;;
        doctor_no_output) UI_MSG="No diagnostic output." ;;
        backend_failed_action) UI_MSG="Check logs or run System diagnostics (4)" ;;
        restart_requested) UI_MSG="Restart requested" ;;
        restart_failed) UI_MSG="Restart failed" ;;
        *) UI_MSG="$1" ;;
    esac
}

ui_t_ru() {
    case "$1" in
        status) UI_MSG="Статус" ;;
        region) UI_MSG="Регион" ;;
        server_region) UI_MSG="Регион сервера" ;;
        active_tunnels) UI_MSG="Активные туннели" ;;
        region_pool) UI_MSG="Пул регионов" ;;
        services) UI_MSG="Сервисы" ;;
        exit_ip) UI_MSG="Exit IP" ;;
        socks5) UI_MSG="SOCKS5" ;;
        uptime) UI_MSG="Аптайм" ;;
        memory_rss) UI_MSG="Память RSS" ;;
        watchdog) UI_MSG="Watchdog" ;;
        reason) UI_MSG="Причина" ;;
        action) UI_MSG="Действие" ;;
        request) UI_MSG="Запрошен" ;;
        actual_exit) UI_MSG="Фактический выход" ;;
        mode) UI_MSG="Режим" ;;
        confirmed) UI_MSG="Подтверждено" ;;
        key) UI_MSG="Ключ" ;;
        current) UI_MSG="Текущее" ;;
        allowed) UI_MSG="Допустимо" ;;
        default) UI_MSG="По умолчанию" ;;
        applies) UI_MSG="Применение" ;;
        result) UI_MSG="Результат" ;;
        state) UI_MSG="Состояние" ;;
        generation) UI_MSG="Поколение" ;;
        checked) UI_MSG="Проверено" ;;
        path) UI_MSG="Путь" ;;
        target) UI_MSG="Цель" ;;
        phase) UI_MSG="Фаза" ;;
        https_ttfb) UI_MSG="HTTPS TTFB" ;;
        download) UI_MSG="Загрузка" ;;
        throughput) UI_MSG="Скорость" ;;
        installed) UI_MSG="Установлено" ;;
        latest) UI_MSG="Доступно" ;;
        rollback) UI_MSG="Откат" ;;
        service) UI_MSG="Сервис" ;;
        install) UI_MSG="Установка" ;;
        output) UI_MSG="Файл" ;;
        privacy) UI_MSG="Приватность" ;;
        upload) UI_MSG="Отправка" ;;
        summary) UI_MSG="Итог" ;;
        verdict) UI_MSG="Вердикт" ;;
        detail) UI_MSG="Детали" ;;
        note) UI_MSG="Примечание" ;;
        mechanism) UI_MSG="Механизм" ;;
        memory_limit) UI_MSG="Лимит памяти" ;;
        http_proxy) UI_MSG="HTTP-прокси" ;;
        ssh_window) UI_MSG="Окно SSH" ;;
        installing) UI_MSG="Установка" ;;
        stage) UI_MSG="Этап" ;;
        progress) UI_MSG="Прогресс" ;;
        target_version) UI_MSG="Цель" ;;
        current_version) UI_MSG="Текущая" ;;
        enabled) UI_MSG="Включён" ;;
        disabled) UI_MSG="Выключен" ;;
        automatic) UI_MSG="Автоматически" ;;
        manual) UI_MSG="Вручную" ;;
        not_verified) UI_MSG="Не подтверждено" ;;
        not_available) UI_MSG="Недоступно" ;;
        not_checked) UI_MSG="Не проверялось" ;;
        up_to_date) UI_MSG="Актуальная версия" ;;
        local_file_only) UI_MSG="Только локальный файл" ;;
        privacy_masked) UI_MSG="IP, MAC и токены маскируются" ;;
        never) UI_MSG="Никогда" ;;
        active) UI_MSG="Активен" ;;
        inactive) UI_MSG="Неактивен" ;;
        idle) UI_MSG="Ожидание" ;;
        cron_mode) UI_MSG="Cron" ;;
        restart_if_running) UI_MSG="Перезапуск, если запущен" ;;
        restart_service) UI_MSG="Перезапуск сервиса" ;;
        will_stop) UI_MSG="запущен (будет остановлен)" ;;
        fixed) UI_MSG="фиксировано" ;;
        off) UI_MSG="выкл" ;;
        on) UI_MSG="вкл" ;;
        back) UI_MSG="Назад" ;;
        exit_word) UI_MSG="Выход" ;;
        product) UI_MSG="psiphon-keenetic" ;;
        st_stopped) UI_MSG="Остановлено" ;;
        st_connecting) UI_MSG="Подключение" ;;
        st_connected) UI_MSG="Подключено" ;;
        st_reconnecting) UI_MSG="Переподключение" ;;
        st_backoff) UI_MSG="Ожидание повтора" ;;
        st_upstream_down) UI_MSG="Сеть недоступна" ;;
        st_local_error) UI_MSG="Локальная ошибка" ;;
        st_unknown) UI_MSG="Не подтверждено" ;;
        wd_active) UI_MSG="Активен" ;;
        wd_cron) UI_MSG="Cron" ;;
        wd_inactive) UI_MSG="Неактивен" ;;
        wd_idle) UI_MSG="Ожидание" ;;
        wd_disabled) UI_MSG="Выключен" ;;
        menu_connection) UI_MSG="Подключение" ;;
        menu_settings) UI_MSG="Настройки" ;;
        menu_diagnostics) UI_MSG="Диагностика" ;;
        menu_update) UI_MSG="Обновление" ;;
        menu_uninstall) UI_MSG="Удаление" ;;
        menu_exit) UI_MSG="Выход" ;;
        conn_start) UI_MSG="Запустить" ;;
        conn_stop) UI_MSG="Остановить" ;;
        conn_reconnect) UI_MSG="Переподключить" ;;
        conn_select_region) UI_MSG="Выбрать регион" ;;
        conn_back) UI_MSG="Назад" ;;
        settings_proxy) UI_MSG="Настройки прокси" ;;
        settings_watchdog) UI_MSG="Watchdog" ;;
        settings_memory) UI_MSG="Настройки памяти" ;;
        settings_autostart) UI_MSG="Автозапуск" ;;
        settings_export) UI_MSG="Экспорт конфигурации" ;;
        settings_ndm) UI_MSG="Keenetic NDM Proxy (экспериментально)" ;;
        title_ndm) UI_MSG="Keenetic NDM Proxy (экспериментально)" ;;
        ndm_setup) UI_MSG="Создать / обновить NDM Proxy" ;;
        ndm_remove) UI_MSG="Удалить NDM Proxy" ;;
        settings_back) UI_MSG="Назад" ;;
        diag_check) UI_MSG="Проверка соединения" ;;
        diag_speedtest) UI_MSG="Тест скорости" ;;
        diag_logs) UI_MSG="Логи" ;;
        diag_doctor) UI_MSG="Системная диагностика" ;;
        diag_report) UI_MSG="Экспорт диагностического отчёта" ;;
        diag_back) UI_MSG="Назад" ;;
        update_check) UI_MSG="Проверить обновления" ;;
        update_install) UI_MSG="Установить обновление" ;;
        update_rollback) UI_MSG="Откатить" ;;
        update_back) UI_MSG="Назад" ;;
        uninstall_keep) UI_MSG="Сохранить конфигурацию" ;;
        uninstall_complete) UI_MSG="Полное удаление" ;;
        uninstall_back) UI_MSG="Назад" ;;
        uninstall_keep_label) UI_MSG="Сохранить" ;;
        uninstall_remove_label) UI_MSG="Удалить" ;;
        uninstall_keep_remove_short) UI_MSG="бинарники, ссылки, init-скрипт, конфиг, логи, runtime" ;;
        uninstall_complete_remove_short) UI_MSG="всё, включая настройки и данные Psiphon" ;;
        uninstall_keep_line1) UI_MSG="/opt/etc/psiphon/settings.conf" ;;
        uninstall_keep_line2) UI_MSG="/opt/var/lib/psiphon/data/" ;;
        prompt_select_action) UI_MSG="Выберите действие:" ;;
        prompt_select_setting) UI_MSG="Выберите параметр:" ;;
        prompt_select_log) UI_MSG="Выберите лог:" ;;
        prompt_select_size) UI_MSG="Выберите объём теста:" ;;
        prompt_select_format) UI_MSG="Выберите формат:" ;;
        prompt_region) UI_MSG="Выберите действие или введите код страны:" ;;
        prompt_new_value) UI_MSG="Новое значение (пусто — отмена):" ;;
        prompt_press_enter) UI_MSG="Нажмите Enter, чтобы продолжить…" ;;
        prompt_press_enter_return) UI_MSG="Нажмите Enter, чтобы вернуться…" ;;
        prompt_press_enter_exit) UI_MSG="Нажмите Enter для выхода; запустите psiphon заново, чтобы загрузить установленную версию." ;;
        prompt_confirm_yes) UI_MSG="Введите 'yes' для продолжения:" ;;
        prompt_continue_yn) UI_MSG="Продолжить? [y/N]:" ;;
        prompt_restart_apply) UI_MSG="Перезапустить сервис сейчас? [y/N]:" ;;
        hint_connecting) UI_MSG="Холодный старт может занять 30–90 с в сложных сетях." ;;
        hint_auto_regions) UI_MSG="В автоматическом режиме регион выхода выбирает Psiphon Core." ;;
        hint_edited_press) UI_MSG="Нажмите Enter для изменения или выберите пункт меню." ;;
        hint_live_logs) UI_MSG="Ctrl+C — вернуться" ;;
        hint_cancel) UI_MSG="Ctrl+C — отмена" ;;
        hint_clear_deny_regions) UI_MSG="Введите 'clear', чтобы очистить список запрещённых регионов." ;;
        hint_not_uploaded) UI_MSG="Никуда не отправляется." ;;
        cfg_SOCKS_PORT) UI_MSG="Порт SOCKS5" ;;
        cfg_HTTP_ENABLED) UI_MSG="HTTP-прокси" ;;
        cfg_HTTP_PORT) UI_MSG="Порт HTTP" ;;
        cfg_SSH_CHANNEL_WINDOW) UI_MSG="Окно SSH-канала" ;;
        cfg_TUNNEL_POOL_SIZE) UI_MSG="Размер пула туннелей" ;;
        cfg_POOL_PROBE_SAMPLES) UI_MSG="Пробы пула (samples)" ;;
        cfg_PROBE_ENGINE) UI_MSG="Движок проверок" ;;
        cfg_PROBE_TLS_PROFILE) UI_MSG="TLS-профиль проверок" ;;
        cfg_GOMEMLIMIT) UI_MSG="Лимит памяти (GOMEMLIMIT)" ;;
        cfg_WATCHDOG_ENABLED) UI_MSG="Включён" ;;
        cfg_WATCHDOG_MODE) UI_MSG="Режим" ;;
        cfg_WATCHDOG_PROFILE) UI_MSG="Профиль" ;;
        cfg_CHECK_INTERVAL_SEC) UI_MSG="Интервал проверки" ;;
        cfg_RETRY_INTERVAL_SEC) UI_MSG="Интервал повтора" ;;
        cfg_STARTUP_GRACE_SEC) UI_MSG="Задержка старта" ;;
        cfg_DENY_REGIONS) UI_MSG="Запрещённые регионы" ;;
        cfg_REGION_POOL) UI_MSG="Пул регионов" ;;
        cfg_REGION_POOL_FALLBACK_AUTO) UI_MSG="Fallback на auto" ;;
        cfg_PROTOCOL_POLICY) UI_MSG="Политика протоколов" ;;
        cfg_DISABLE_TACTICS) UI_MSG="Отключить тактики" ;;
        cfg_DPI_PROTECTION) UI_MSG="DPI-защита" ;;
        dpi_default) UI_MSG="По умолчанию" ;;
        dpi_experimental) UI_MSG="Экспериментально" ;;
        cfg_FAIL_THRESHOLD) UI_MSG="Порог ошибок" ;;
        cfg_TURBO_MODE) UI_MSG="Turbo-режим" ;;
        cfg_BULK_TEST_MB) UI_MSG="Объём speed-теста" ;;
        cfg_MIN_THROUGHPUT_KBPS) UI_MSG="Мин. скорость" ;;
        cfg_STABLE_CHECK_INTERVAL_SEC) UI_MSG="Стабильный интервал" ;;
        cfg_GOOGLE_CHECK_INTERVAL_SEC) UI_MSG="Интервал Google" ;;
        cfg_CHECK_YOUTUBE) UI_MSG="Проверка YouTube" ;;
        cfg_YOUTUBE_CHECK_INTERVAL_SEC) UI_MSG="Интервал YouTube" ;;
        cfg_SEEK_GL_RU) UI_MSG="Искать GL=RU" ;;
        cfg_CHECK_GEMINI) UI_MSG="Проверка Gemini" ;;
        cfg_GEMINI_CHECK_INTERVAL_SEC) UI_MSG="Интервал Gemini" ;;
        cfg_CHECK_AISTUDIO) UI_MSG="Проверка AI Studio" ;;
        cfg_AISTUDIO_CHECK_INTERVAL_SEC) UI_MSG="Интервал AI Studio" ;;
        cfg_CHECK_CUSTOM) UI_MSG="Своя проверка" ;;
        cfg_CUSTOM_CHECK_URL) UI_MSG="URL своей проверки" ;;
        cfg_CUSTOM_CHECK_ROTATE) UI_MSG="Ротация своей пров." ;;
        cfg_ROTATE_TIMEOUT_SEC) UI_MSG="Таймаут ротации" ;;
        cfg_TUNNEL_READY_TIMEOUT_SEC) UI_MSG="Таймаут готовности" ;;
        cfg_POST_ROTATE_POLL_SEC) UI_MSG="Опрос после ротации" ;;
        cfg_MAX_IMMEDIATE_ROTATIONS) UI_MSG="Макс. быстр. ротаций" ;;
        cfg_MAX_ROTATIONS_PER_HOUR) UI_MSG="Ротаций в час" ;;
        cfg_LOG_MAX_KB) UI_MSG="Макс. размер лога" ;;
        cfg_LOG_KEEP_KB) UI_MSG="Хвост лога" ;;
        cfg_AUTOSTART_ENABLED) UI_MSG="Автозапуск при загрузке" ;;
        cfg_EGRESS_REGION) UI_MSG="Регион выхода" ;;
        effect_restart_service) UI_MSG="Перезапуск сервиса" ;;
        effect_watchdog_immediate) UI_MSG="Применяется сразу" ;;
        effect_next_check) UI_MSG="Со следующей проверки watchdog" ;;
        effect_next_rotation) UI_MSG="Со следующей ротации логов" ;;
        effect_boot_only) UI_MSG="Только при следующей загрузке" ;;
        effect_none) UI_MSG="Перезапуск не нужен" ;;
        bulk_test_warning) UI_MSG="Включение объёма speed-теста добавит периодические проверки скорости в watchdog." ;;
        autostart_mechanism) UI_MSG="Entware rc.unslung" ;;
        autostart_note) UI_MSG="Исполняемый S99psiphon запускается /opt/etc/init.d/rc.unslung при загрузке. Ручной запуск всегда доступен." ;;
        autostart_enable) UI_MSG="Включить автозапуск" ;;
        autostart_disable) UI_MSG="Выключить автозапуск" ;;
        memory_gogc) UI_MSG="50 (фиксировано)" ;;
        rss) UI_MSG="RSS" ;;
        region_auto) UI_MSG="Авто" ;;
        region_automatic_mode) UI_MSG="Автоматический режим" ;;
        region_enter_code) UI_MSG="Ввести код страны…" ;;
        region_not_reported) UI_MSG="Ещё не получен. Доступность страны подтвердить нельзя." ;;
        region_not_reported_short) UI_MSG="Ещё не получен" ;;
        region_stale) UI_MSG="Список регионов устарел (от прошлого подключения). Доступность страны подтвердить нельзя." ;;
        region_loading) UI_MSG="Загрузка подтверждённых регионов…" ;;
        region_requested_prefix) UI_MSG="Запрошен" ;;
        region_saved_label) UI_MSG="Сохранено" ;;
        region_result_running) UI_MSG="Запрошено новое подключение. Фактический регион и IP зависят от сервера Psiphon Core и подтверждаются свежей проверкой соединения." ;;
        region_result_stopped) UI_MSG="Регион сохранён; применится при следующем запуске." ;;
        region_title) UI_MSG="Регион" ;;
        export_socks5) UI_MSG="SOCKS5 URI" ;;
        export_http) UI_MSG="HTTP proxy URI" ;;
        export_singbox) UI_MSG="sing-box outbound" ;;
        export_xray) UI_MSG="Xray outbound" ;;
        export_save) UI_MSG="Сохранить в файл…" ;;
        export_back) UI_MSG="Назад" ;;
        export_title) UI_MSG="Экспорт конфигурации" ;;
        export_http_disabled) UI_MSG="HTTP-прокси выключен (HTTP_ENABLED=0)." ;;
        export_save_prompt) UI_MSG="Сохранить в файл:" ;;
        check_title) UI_MSG="Проверка соединения" ;;
        check_verified) UI_MSG="Подтверждено" ;;
        check_failed) UI_MSG="Ошибка" ;;
        check_busy) UI_MSG="Занято — повторите" ;;
        check_connecting) UI_MSG="Подключение" ;;
        check_waiting) UI_MSG="Ожидание повтора" ;;
        doctor_title) UI_MSG="Системная диагностика" ;;
        doctor_healthy) UI_MSG="В норме" ;;
        doctor_attention) UI_MSG="Требует внимания" ;;
        doctor_ok) UI_MSG="OK" ;;
        doctor_warn) UI_MSG="WARN" ;;
        doctor_fail) UI_MSG="FAIL" ;;
        speedtest_title) UI_MSG="Тест скорости" ;;
        speedtest_path_value) UI_MSG="HTTPS через SOCKS5" ;;
        speedtest_measuring) UI_MSG="Измерение HTTPS TTFB через SOCKS5…" ;;
        speedtest_latency_phase) UI_MSG="HTTPS-задержка" ;;
        speedtest_download_phase) UI_MSG="HTTPS-загрузка" ;;
        speedtest_completed) UI_MSG="Завершено" ;;
        speedtest_cancelled) UI_MSG="Отменено" ;;
        speedtest_failed) UI_MSG="Ошибка" ;;
        speedtest_cancel_note) UI_MSG="Прервано пользователем; результат не записан." ;;
        speedtest_requires) UI_MSG="Для теста нужен подтверждённый туннель и loopback SOCKS5." ;;
        speedtest_check_action) UI_MSG="Запустите подключение или проверку соединения (1)" ;;
        speedtest_downloading_prefix) UI_MSG="Загрузка" ;;
        speedtest_current_state) UI_MSG="Текущее состояние" ;;
        logs_title) UI_MSG="Логи" ;;
        log_client) UI_MSG="Лог клиента (client.log)" ;;
        log_supervisor) UI_MSG="Лог супервизора (supervisor.log)" ;;
        log_watchdog) UI_MSG="Лог watchdog (watchdog.log)" ;;
        log_back) UI_MSG="Назад" ;;
        log_live_suffix) UI_MSG="live" ;;
        report_title) UI_MSG="Диагностический отчёт" ;;
        report_path_prompt) UI_MSG="Путь" ;;
        report_saved_prefix) UI_MSG="Отчёт сохранён локально:" ;;
        update_title) UI_MSG="Обновление" ;;
        update_channel) UI_MSG="Релизы GitHub" ;;
        update_check_failed) UI_MSG="Не удалось проверить обновления:" ;;
        update_installing_prefix) UI_MSG="Установка обновления" ;;
        update_stage_downloading) UI_MSG="Загрузка архива…" ;;
        update_complete) UI_MSG="Обновление завершено" ;;
        update_interrupted) UI_MSG="Обновление прервано. Восстановление выполнится при следующем запуске/установке." ;;
        update_no_rollback) UI_MSG="Предыдущая версия для отката недоступна." ;;
        update_rollback_title) UI_MSG="Откат" ;;
        update_rollback_failed) UI_MSG="Откат не выполнен:" ;;
        uninstall_title) UI_MSG="Удаление" ;;
        uninstall_confirm_keep) UI_MSG="Удалить psiphon-keenetic и сохранить конфигурацию?" ;;
        uninstall_confirm_complete) UI_MSG="Полностью удалить psiphon-keenetic и ВСЕ настройки/данные?" ;;
        uninstall_removed_label) UI_MSG="Удаляется:" ;;
        uninstall_kept_label) UI_MSG="Сохраняется:" ;;
        uninstall_cancelled) UI_MSG="Удаление отменено." ;;
        uninstall_failed) UI_MSG="Удаление не выполнено:" ;;
        uninstall_done_keep) UI_MSG="psiphon-keenetic удалён (настройки и данные сохранены)" ;;
        uninstall_done_complete) UI_MSG="psiphon-keenetic удалён" ;;
        act_service_title) UI_MSG="Сервис" ;;
        act_start_requested) UI_MSG="Запуск запрошен" ;;
        act_stopped) UI_MSG="Остановлено" ;;
        act_start_note) UI_MSG="Запуск может занять 30–90 с. Проверьте через Connection check." ;;
        act_reconnect_title) UI_MSG="Переподключение" ;;
        act_new_client) UI_MSG="Новый клиент запущен" ;;
        act_reconnect_note) UI_MSG="Туннель подключается в фоне. Смена exit IP не гарантируется; проверьте через Connection check." ;;
        act_failed_title) UI_MSG="Операция не выполнена" ;;
        act_wait_try) UI_MSG="Подождите и повторите" ;;
        msg_requires_root) UI_MSG="Для этого действия нужны права root." ;;
        msg_invalid_choice_prefix) UI_MSG="Неверный выбор" ;;
        msg_invalid_choice_hint) UI_MSG="Введите номер пункта или b/0." ;;
        msg_service_stopped_start_first) UI_MSG="Сервис остановлен. Сначала запустите его." ;;
        msg_regions_unconfirmed) UI_MSG="не входит в список, подтверждённый Psiphon Core." ;;
        msg_availability_not_guaranteed) UI_MSG="Доступность не гарантируется." ;;
        msg_cancelled) UI_MSG="Отменено." ;;
        msg_saved) UI_MSG="Сохранено" ;;
        msg_set_prefix) UI_MSG="установлен в" ;;
        msg_no_previous_rollback) UI_MSG="Предыдущая версия для отката недоступна." ;;
        msg_press_enter_return) UI_MSG="Нажмите Enter, чтобы вернуться…" ;;
        msg_restart_required) UI_MSG="Перезапустить сервис сейчас? [y/N]:" ;;
        msg_unexpected_eof) UI_MSG="Ввод закрыт; выход." ;;
        msg_backend_error) UI_MSG="Команда backend завершилась ошибкой:" ;;
        msg_backend_no_data) UI_MSG="Не удалось получить состояние сервиса." ;;
        msg_retry_hint) UI_MSG="Проверьте логи или системную диагностику." ;;
        title_region) UI_MSG="Регион" ;;
        title_service) UI_MSG="Сервис" ;;
        title_connection) UI_MSG="Подключение" ;;
        title_system) UI_MSG="Система" ;;
        title_diagnostics) UI_MSG="Диагностика" ;;
        title_settings) UI_MSG="Настройки" ;;
        title_proxy) UI_MSG="Настройки прокси" ;;
        title_memory) UI_MSG="Настройки памяти" ;;
        title_autostart) UI_MSG="Автозапуск" ;;
        title_watchdog) UI_MSG="Watchdog" ;;
        title_speedtest) UI_MSG="Тест скорости" ;;
        title_export) UI_MSG="Экспорт конфигурации" ;;
        title_update_done) UI_MSG="Обновление завершено" ;;
        title_operation_failed) UI_MSG="Операция не выполнена" ;;
        listener) UI_MSG="Слушатель" ;;
        last_check) UI_MSG="Последняя проверка" ;;
        save_path) UI_MSG="Сохранить в файл:" ;;
        overwrite_confirm) UI_MSG="Файл существует. Перезаписать? [y/N]:" ;;
        path_required) UI_MSG="Нужно указать путь к файлу." ;;
        file_saved) UI_MSG="Сохранено" ;;
        file_save_failed) UI_MSG="Не удалось записать файл:" ;;
        err_client_exit) UI_MSG="Клиент Psiphon завершился" ;;
        err_dns) UI_MSG="Ошибка DNS" ;;
        err_conn_failed) UI_MSG="Ошибка подключения" ;;
        err_timeout) UI_MSG="Таймаут подключения" ;;
        err_tls) UI_MSG="Ошибка TLS" ;;
        err_upstream) UI_MSG="Сеть провайдера недоступна" ;;
        err_listener) UI_MSG="Локальный прокси недоступен" ;;
        err_tunnel) UI_MSG="Проверка туннеля не удалась" ;;
        err_slow) UI_MSG="Туннель слишком медленный" ;;
        err_not_ready) UI_MSG="Новое подключение не готово" ;;
        err_generic) UI_MSG="Проверка соединения не удалась" ;;
        err_service) UI_MSG="Операция с сервисом не выполнена" ;;
        act_run_conn_check) UI_MSG="Запустите Connection check (3)" ;;
        act_check_wan) UI_MSG="Проверьте WAN роутера; запустите Диагностику (3)" ;;
        act_check_dns) UI_MSG="Проверьте WAN/DNS; запустите Системную диагностику (4)" ;;
        act_retry) UI_MSG="Подождите и повторите или выберите Переподключить" ;;
        act_run_diag) UI_MSG="Запустите Системную диагностику (4)" ;;
        act_run_logs) UI_MSG="Проверьте Логи (3) или Системную диагностику (4)" ;;
        act_reconnect) UI_MSG="Переподключите или запустите Тест скорости (2)" ;;
        act_check_tunnel) UI_MSG="Запустите Connection check (1) или Логи (3)" ;;
        act_start_conn) UI_MSG="Запустите подключение или Connection check (1)" ;;
        act_check_settings) UI_MSG="Проверьте настройки в разделе Настройки (2)" ;;
        act_fix_value) UI_MSG="Введите корректное значение или вернитесь" ;;
        act_try_again) UI_MSG="Подождите и повторите" ;;
        rollback_available_prefix) UI_MSG="Доступно" ;;
        unavailable_hint) UI_MSG="Результат не записан." ;;
        setup_title) UI_MSG="Установка" ;;
        install_step1) UI_MSG="Шаг 1/4: Регион выхода" ;;
        install_step2) UI_MSG="Шаг 2/4: Локальный порт SOCKS5" ;;
        install_step3) UI_MSG="Шаг 3/4: Локальный HTTP-прокси" ;;
        install_step4) UI_MSG="Шаг 4/4: Watchdog" ;;
        uninstall_removes_all) UI_MSG="Удаляет все бинарники, конфиг, настройки, данные Psiphon, логи и runtime-файлы." ;;
        uninstall_irreversible) UI_MSG="Операция необратима." ;;
        menu_sep) UI_MSG="›" ;;
        latest_error) UI_MSG="Проверка не удалась" ;;
        doctor_no_output) UI_MSG="Нет вывода диагностики." ;;
        backend_failed_action) UI_MSG="Проверьте логи или системную диагностику (4)" ;;
        restart_requested) UI_MSG="Перезапуск запрошен" ;;
        restart_failed) UI_MSG="Перезапуск не выполнен" ;;
        *) ui_t_en "$1" ;;
    esac

}

ui_t() {
    if [ "${UI_LANG:-en}" = ru ]; then
        ui_t_ru "$1"
    else
        ui_t_en "$1"
    fi
    ui_ascii_fold_msg
}

# Formats a small number of trusted templates with sanitized arguments.
# Usage: ui_tf KEY [ARG1 [ARG2]]
ui_tf() {
    _uitf_key=${1:-}
    shift 2>/dev/null || true
    _uitf_a=${1:-}
    _uitf_b=${2:-}
    _uitf_c=${3:-}
    case "${UI_LANG:-en}:$_uitf_key" in
        en:verified_age) UI_MSG="verified ${_uitf_a}s ago" ;;
        ru:verified_age) UI_MSG="подтверждено ${_uitf_a} с назад" ;;
        en:not_verified_age) UI_MSG="not verified (${_uitf_a}s old)" ;;
        ru:not_verified_age) UI_MSG="не подтверждено (возраст ${_uitf_a} с)" ;;
        en:speed_latency) UI_MSG="${_uitf_a} ms (median of ${_uitf_b})" ;;
        ru:speed_latency) UI_MSG="${_uitf_a} мс (медиана из ${_uitf_b})" ;;
        en:speed_download) UI_MSG="${_uitf_a} in ${_uitf_b} s" ;;
        ru:speed_download) UI_MSG="${_uitf_a} за ${_uitf_b} с" ;;
        en:update_available) UI_MSG="${_uitf_a} (update available)" ;;
        ru:update_available) UI_MSG="${_uitf_a} (доступно обновление)" ;;
        en:update_installing) UI_MSG="${_uitf_a} -> ${_uitf_b}" ;;
        ru:update_installing) UI_MSG="${_uitf_a} -> ${_uitf_b}" ;;
        en:update_complete) UI_MSG="Updated psiphon-keenetic ${_uitf_a} -> ${_uitf_b}" ;;
        ru:update_complete) UI_MSG="psiphon-keenetic обновлён ${_uitf_a} -> ${_uitf_b}" ;;
        en:rollback_confirm) UI_MSG="Roll back from ${_uitf_a} to ${_uitf_b}?" ;;
        ru:rollback_confirm) UI_MSG="Откатить с ${_uitf_a} на ${_uitf_b}?" ;;
        en:rollback_done) UI_MSG="Rolled back ${_uitf_a} -> ${_uitf_b}" ;;
        ru:rollback_done) UI_MSG="Выполнен откат ${_uitf_a} -> ${_uitf_b}" ;;
        en:rollback_failed) UI_MSG="Rollback failed: ${_uitf_a}" ;;
        ru:rollback_failed) UI_MSG="Откат не выполнен: ${_uitf_a}" ;;
        en:doctor_summary) UI_MSG="${_uitf_a} OK · ${_uitf_b} WARN · ${_uitf_c} FAIL" ;;
        ru:doctor_summary) UI_MSG="${_uitf_a} OK · ${_uitf_b} WARN · ${_uitf_c} FAIL" ;;
        en:key_set) UI_MSG="${_uitf_a} set to ${_uitf_b}" ;;
        ru:key_set) UI_MSG="${_uitf_a}: установлено ${_uitf_b}" ;;
        en:saved_path) UI_MSG="Saved (0600): ${_uitf_a}" ;;
        ru:saved_path) UI_MSG="Сохранено (0600): ${_uitf_a}" ;;
        en:report_saved) UI_MSG="Report saved locally: ${_uitf_a}" ;;
        ru:report_saved) UI_MSG="Отчёт сохранён локально: ${_uitf_a}" ;;
        en:age_ago) UI_MSG="${_uitf_a} s ago" ;;
        ru:age_ago) UI_MSG="${_uitf_a} с назад" ;;
        en:unconfirmed_region) UI_MSG="${_uitf_a} is not in the list confirmed by Psiphon Core." ;;
        ru:unconfirmed_region) UI_MSG="${_uitf_a} не входит в список, подтверждённый Psiphon Core." ;;
        en:updated_note) UI_MSG="Updated psiphon-keenetic ${_uitf_a} -> ${_uitf_b}" ;;
        *) ui_t "$_uitf_key"; return 0 ;;
    esac
    ui_ascii_fold_msg
}
# <<< psiphon-ui <<<
ui_init
ROOT="${PSIPHON_ROOT:-}"
ROOT="${ROOT%/}"
PREFIX="$ROOT/opt"
TMPBASE="$ROOT/tmp"

LIB_DIR="$PREFIX/lib/psiphon"
BIN_DIR="$PREFIX/bin"
SBIN_DIR="$PREFIX/sbin"
INIT_DEST="$PREFIX/etc/init.d/S99psiphon"
SETTINGS_DIR="$PREFIX/etc/psiphon"
SETTINGS="$SETTINGS_DIR/settings.conf"
TEMPLATE_LINK="$SETTINGS_DIR/psiphon.config.in"
CONFIG_FILE="$SETTINGS_DIR/psiphon.config"
VAR_DIR="$PREFIX/var/lib/psiphon"
DATA_DIR="$VAR_DIR/data"

# Physical path of /opt (and of the PSIPHON_ROOT test root). Process listings
# on macOS canonicalize /var -> /private/var, so match both spellings.
REAL_PREFIX="$PREFIX"
if [ -d "$PREFIX" ]; then
    _un_real_prefix="$(CDPATH='' cd -P "$PREFIX" 2>/dev/null && pwd)" || _un_real_prefix=""
    [ -n "$_un_real_prefix" ] && REAL_PREFIX="$_un_real_prefix"
fi

YES=0
KEEP_CONFIG=0
CR="$(printf '\r')"

OPS_LOCK="$TMPBASE/psiphon.ops.lock"
OPS_LOCK_OWNED=0
OPS_LOCK_TOKEN=""
PSIPHON_LOCK_LABEL="${PSIPHON_LOCK_LABEL:-uninstall.sh}"

# >>> psiphon-proc (generated from lib/proc.sh; run tools/sync-proc.sh) >>>
# Do not edit this block by hand. Canonical source is lib/proc.sh.
# Canonical process-identity and argv-ownership helpers for psiphon-keenetic.
# Embedded into the 7 shell entrypoints via tools/sync-proc.sh so standalone
# scripts (install.sh, uninstall.sh) and daemons share one exact implementation
# without runtime dot-sourcing.
#
# Expected globals in caller: PREFIX, REAL_PREFIX.

proc_identity() {
    _pi_pid=$1
    case "$_pi_pid" in ''|*[!0-9]*) return 1 ;; esac
    if [ -r "/proc/$_pi_pid/stat" ]; then
        _pi_rest="$(sed 's/^.*) //' "/proc/$_pi_pid/stat" 2>/dev/null)" || return 1
        _pi_state="$(printf '%s\n' "$_pi_rest" | awk '{print $1}')"
        _pi_start="$(printf '%s\n' "$_pi_rest" | awk '{print $20}')"
        case "$_pi_state" in ''|Z*) return 1 ;; esac
        case "$_pi_start" in ''|*[!0-9]*) return 1 ;; esac
        printf 'linux:%s\n' "$_pi_start"
        return 0
    fi
    if command -v ps >/dev/null 2>&1; then
        _pi_stat="$(ps -o stat= -p "$_pi_pid" 2>/dev/null | tr -d ' ')"
        [ -n "$_pi_stat" ] || return 1
        case "$_pi_stat" in Z*) return 1 ;; esac
        _pi_start="$(ps -o lstart= -p "$_pi_pid" 2>/dev/null | tr -d ' \t\r\n')"
        [ -n "$_pi_start" ] || _pi_start="alive"
        printf 'ps:%s\n' "$_pi_start"
        return 0
    fi
    kill -0 "$_pi_pid" 2>/dev/null || return 1
    printf 'alive\n'
}

# Exact argv-token ownership check: matches stable /opt/sbin/<name> or a
# versioned /opt/lib/psiphon/<version>/sbin/<name> token. It never matches a
# substring embedded in an unrelated argument.
cmd_matches_name() {
    _cmn_pid=$1
    _cmn_name=$2
    case "$_cmn_pid" in ''|*[!0-9]*) return 1 ;; esac
    if [ -r "/proc/$_cmn_pid/cmdline" ]; then
        tr '\0' '\n' < "/proc/$_cmn_pid/cmdline" 2>/dev/null | awk -v p="$PREFIX" -v rp="$REAL_PREFIX" -v n="$_cmn_name" '
            function vpath(t, base, rest, slash, ver, tail) {
                if (index(t, base) != 1) return 0
                rest = substr(t, length(base) + 1)
                slash = index(rest, "/")
                if (slash <= 1) return 0
                ver = substr(rest, 1, slash - 1)
                tail = substr(rest, slash + 1)
                if (ver == "." || ver == ".." || index(ver, "/") > 0) return 0
                return tail == "sbin/" n
            }
            function okpath(t) {
                if (t == p "/sbin/" n || t == rp "/sbin/" n) return 1
                if (vpath(t, p "/lib/psiphon/")) return 1
                if (vpath(t, rp "/lib/psiphon/")) return 1
                return 0
            }
            function is_shell(t) {
                return t ~ /(^|\/)(sh|dash|ash|ksh)$/ || t ~ /(^|\/)busybox$/
            }
            { tok[NR] = $0 }
            END {
                found = 0
                if (okpath(tok[1])) found = 1
                if (is_shell(tok[1]) && okpath(tok[2])) found = 1
                if (tok[1] ~ /(^|\/)busybox$/ && tok[2] == "sh" && okpath(tok[3])) found = 1
                exit(found ? 0 : 1)
            }
        ' >/dev/null 2>&1
        return $?
    fi
    ps -o command= -p "$_cmn_pid" 2>/dev/null | awk -v p="$PREFIX" -v rp="$REAL_PREFIX" -v n="$_cmn_name" '
        function vpath(t, base, rest, slash, ver, tail) {
            if (index(t, base) != 1) return 0
            rest = substr(t, length(base) + 1)
            slash = index(rest, "/")
            if (slash <= 1) return 0
            ver = substr(rest, 1, slash - 1)
            tail = substr(rest, slash + 1)
            if (ver == "." || ver == ".." || index(ver, "/") > 0) return 0
            return tail == "sbin/" n
        }
        function okpath(t) {
            if (t == p "/sbin/" n || t == rp "/sbin/" n) return 1
            if (vpath(t, p "/lib/psiphon/")) return 1
            if (vpath(t, rp "/lib/psiphon/")) return 1
            return 0
        }
        function is_shell(t) {
            return t ~ /(^|\/)(sh|dash|ash|ksh)$/ || t ~ /(^|\/)busybox$/
        }
        {
            if (okpath($1)) found = 1
            if (is_shell($1) && okpath($2)) found = 1
            if ($1 ~ /(^|\/)busybox$/ && $2 == "sh" && okpath($3)) found = 1
        }
        END { exit(found ? 0 : 1) }
    ' >/dev/null 2>&1
}
# <<< psiphon-proc <<<

cmd_matches_any_project() {
    _cmap_pid=$1
    case "$_cmap_pid" in ''|*[!0-9]*) return 1 ;; esac
    if [ -r "/proc/$_cmap_pid/cmdline" ]; then
        tr '\0' '\n' < "/proc/$_cmap_pid/cmdline" 2>/dev/null | awk -v p="$PREFIX" -v rp="$REAL_PREFIX" '
            function known(n) {
                return n == "psiphon-supervisor" || n == "psiphon-watchdogd" || \
                       n == "psiphon-watchdog" || n == "psiphon-run" || \
                       n == "psiphon-tunnel-core" || \
                       n == "psiphon-check-youtube" || n == "psiphon-check-gemini" || \
                       n == "psiphon-check-custom" || n == "psiphon-ndm" || \
                       n == "psiphon-probe"
            }
            function projpath(t, sp, lp, rest, slash, ver, tail) {
                if (index(t, sp) == 1) return known(substr(t, length(sp) + 1))
                if (index(t, lp) == 1) {
                    rest = substr(t, length(lp) + 1)
                    slash = index(rest, "/")
                    if (slash <= 1) return 0
                    ver = substr(rest, 1, slash - 1)
                    tail = substr(rest, slash + 1)
                    if (ver == "." || ver == ".." || index(ver, "/") > 0) return 0
                    if (index(tail, "sbin/") != 1) return 0
                    return known(substr(tail, 6))
                }
                return 0
            }
            function proj(t) {
                return projpath(t, p "/sbin/", p "/lib/psiphon/") || \
                       projpath(t, rp "/sbin/", rp "/lib/psiphon/")
            }
            function is_shell(t) {
                return t ~ /(^|\/)(sh|dash|ash|ksh)$/ || t ~ /(^|\/)busybox$/
            }
            { tok[NR] = $0 }
            END {
                found = 0
                if (proj(tok[1])) found = 1
                if (is_shell(tok[1]) && proj(tok[2])) found = 1
                if (tok[1] ~ /(^|\/)busybox$/ && tok[2] == "sh" && proj(tok[3])) found = 1
                exit(found ? 0 : 1)
            }
        ' >/dev/null 2>&1
        return $?
    fi
    ps -o command= -p "$_cmap_pid" 2>/dev/null | awk -v p="$PREFIX" -v rp="$REAL_PREFIX" '
        function known(n) {
            return n == "psiphon-supervisor" || n == "psiphon-watchdogd" || \
                   n == "psiphon-watchdog" || n == "psiphon-run" || \
                   n == "psiphon-tunnel-core"
        }
        function projpath(t, sp, lp, rest, slash, ver, tail) {
            if (index(t, sp) == 1) return known(substr(t, length(sp) + 1))
            if (index(t, lp) == 1) {
                rest = substr(t, length(lp) + 1)
                slash = index(rest, "/")
                if (slash <= 1) return 0
                ver = substr(rest, 1, slash - 1)
                tail = substr(rest, slash + 1)
                if (ver == "." || ver == ".." || index(ver, "/") > 0) return 0
                if (index(tail, "sbin/") != 1) return 0
                return known(substr(tail, 6))
            }
            return 0
        }
        function proj(t) {
            return projpath(t, p "/sbin/", p "/lib/psiphon/") || \
                   projpath(t, rp "/sbin/", rp "/lib/psiphon/")
        }
        function is_shell(t) {
            return t ~ /(^|\/)(sh|dash|ash|ksh)$/ || t ~ /(^|\/)busybox$/
        }
        {
            if (proj($1)) found = 1
            if (is_shell($1) && proj($2)) found = 1
            if ($1 ~ /(^|\/)busybox$/ && $2 == "sh" && proj($3)) found = 1
        }
        END { exit(found ? 0 : 1) }
    ' >/dev/null 2>&1
}

ops_lock_gate_id() {
    _olgi_sid="$(printf '%s' "$1" | tr -cd 'A-Za-z0-9._-')"
    [ -n "$_olgi_sid" ] || _olgi_sid="x"
    printf '%s\n' "$_olgi_sid"
}

ops_lock_gate_live() {
    # A gate participant is named PID-SANITIZED_START_TOKEN. Stale claims are
    # removed only by their unique filename, so a live process's claim can
    # never be deleted by a concurrent cleanup.
    _olgl_pid=${1%%-*}
    _olgl_sid=${1#*-}
    case "$_olgl_pid" in ''|*[!0-9]*) return 1 ;; esac
    [ -n "$_olgl_sid" ] && [ "$_olgl_sid" != "$1" ] || return 1
    _olgl_cur="$(proc_identity "$_olgl_pid" 2>/dev/null || true)"
    [ -n "$_olgl_cur" ] || return 1
    _olgl_cs="$(printf '%s' "$_olgl_cur" | tr -cd 'A-Za-z0-9._-')"
    [ -n "$_olgl_cs" ] || _olgl_cs="x"
    [ "$_olgl_cs" = "$_olgl_sid" ]
}

ops_lock_gate_leave() {
    if [ -n "${_olga_gate:-}" ] && [ -n "${_olga_id:-}" ]; then
        rm -f "$_olga_gate/c.$_olga_id" "$_olga_gate/t.$_olga_id" 2>/dev/null || true
        rmdir "$_olga_gate" 2>/dev/null || true
    fi
    _olga_gate=""
    _olga_id=""
    return 0
}

# Lamport bakery gate around the fixed lock path. Per-participant claim files
# carry their identity in the filename; stale claims are safe to delete
# because a live process can never reuse another process's PID/start pair.
# The fixed OPS_LOCK symlink is inspected, reaped and published only while
# holding this gate, so stale-lock recovery cannot race a live acquisition.
ops_lock_gate_enter() {
    _olga_gate="$OPS_LOCK.gate"
    _olga_pid=$$
    _olga_self="$(proc_identity "$$" 2>/dev/null || printf 'alive')"
    _olga_sid="$(ops_lock_gate_id "$_olga_self")"
    _olga_id="$_olga_pid-$_olga_sid"
    _olga_made=0
    _olga_n=0
    while [ "$_olga_n" -lt 3 ]; do
        _olga_n=$((_olga_n + 1))
        mkdir -p "$_olga_gate" 2>/dev/null || continue
        rm -f "$_olga_gate/c.$_olga_id" "$_olga_gate/t.$_olga_id" 2>/dev/null || true
        if ln -s "choosing" "$_olga_gate/c.$_olga_id" 2>/dev/null; then
            _olga_made=1
            break
        fi
    done
    [ "$_olga_made" = 1 ] || return 1

    _olga_max=0
    for _olga_f in "$_olga_gate"/t.*; do
        [ -e "$_olga_f" ] || [ -L "$_olga_f" ] || continue
        _olga_b=${_olga_f##*/}
        _olga_fid=${_olga_b#t.}
        [ "$_olga_fid" = "$_olga_id" ] && continue
        if ! ops_lock_gate_live "$_olga_fid"; then
            rm -f "$_olga_f" 2>/dev/null || true
            continue
        fi
        _olga_val="$(readlink "$_olga_f" 2>/dev/null || true)"
        case "$_olga_val" in ''|*[!0-9]*) _olga_val=0 ;; esac
        if [ "$_olga_val" -gt "$_olga_max" ] 2>/dev/null; then
            _olga_max=$_olga_val
        fi
    done
    _olga_ticket=$((_olga_max + 1))
    if ! ln -s "$_olga_ticket" "$_olga_gate/t.$_olga_id" 2>/dev/null; then
        rm -f "$_olga_gate/c.$_olga_id" 2>/dev/null || true
        ops_lock_gate_leave
        return 1
    fi
    rm -f "$_olga_gate/c.$_olga_id" 2>/dev/null || true

    while :; do
        _olga_waiting=0
        for _olga_f in "$_olga_gate"/c.*; do
            [ -e "$_olga_f" ] || [ -L "$_olga_f" ] || continue
            _olga_b=${_olga_f##*/}
            _olga_fid=${_olga_b#c.}
            [ "$_olga_fid" = "$_olga_id" ] && continue
            if ops_lock_gate_live "$_olga_fid"; then
                _olga_waiting=1
            else
                rm -f "$_olga_f" 2>/dev/null || true
            fi
        done
        _olga_ahead=0
        for _olga_f in "$_olga_gate"/t.*; do
            [ -e "$_olga_f" ] || [ -L "$_olga_f" ] || continue
            _olga_b=${_olga_f##*/}
            _olga_fid=${_olga_b#t.}
            [ "$_olga_fid" = "$_olga_id" ] && continue
            if ! ops_lock_gate_live "$_olga_fid"; then
                rm -f "$_olga_f" 2>/dev/null || true
                continue
            fi
            _olga_val="$(readlink "$_olga_f" 2>/dev/null || true)"
            case "$_olga_val" in ''|*[!0-9]*) _olga_val=0 ;; esac
            _olga_fpid=${_olga_fid%%-*}
            if [ "$_olga_val" -lt "$_olga_ticket" ] 2>/dev/null; then
                _olga_ahead=1
            elif [ "$_olga_val" -eq "$_olga_ticket" ] 2>/dev/null && \
                 [ "$_olga_fpid" -lt "$_olga_pid" ] 2>/dev/null; then
                _olga_ahead=1
            fi
        done
        if [ "$_olga_waiting" = 0 ] && [ "$_olga_ahead" = 0 ]; then
            return 0
        fi
        if [ "${_olga_deadline:-0}" -le "$(date +%s)" ] 2>/dev/null; then
            ops_lock_gate_leave
            return 2
        fi
        sleep 1 &
        wait $! 2>/dev/null || true
    done
}

ops_lock_snapshot_at() {
    _olsa_path=$1
    SNAP_TYPE="missing"
    SNAP_ID=""
    SNAP_PID=""
    SNAP_START=""
    SNAP_OP=""
    if [ -L "$_olsa_path" ]; then
        SNAP_TYPE="symlink"
        _olsa_raw="$(readlink "$_olsa_path" 2>/dev/null || true)"
        SNAP_ID="S:$_olsa_raw"
        case "$_olsa_raw" in
            *'|'*'|'*)
                SNAP_PID=${_olsa_raw%%|*}
                _olsa_rest=${_olsa_raw#*|}
                SNAP_START=${_olsa_rest%%|*}
                SNAP_OP=${_olsa_rest#*|}
                ;;
        esac
        case "$SNAP_PID" in ''|*[!0-9]*) SNAP_PID="" ;; esac
    elif [ -d "$_olsa_path" ]; then
        SNAP_TYPE="dir"
        if [ -r "$_olsa_path/pid" ]; then
            IFS= read -r SNAP_PID < "$_olsa_path/pid" || true
        fi
        if [ -r "$_olsa_path/start" ]; then
            IFS= read -r SNAP_START < "$_olsa_path/start" || true
        fi
        if [ -r "$_olsa_path/op" ]; then
            IFS= read -r SNAP_OP < "$_olsa_path/op" || true
        fi
        SNAP_PID="${SNAP_PID%"$CR"}"
        SNAP_START="${SNAP_START%"$CR"}"
        SNAP_OP="${SNAP_OP%"$CR"}"
        case "$SNAP_PID" in ''|*[!0-9]*) SNAP_PID="" ;; esac
        SNAP_ID="D:$SNAP_PID|$SNAP_START|$SNAP_OP"
    elif [ -e "$_olsa_path" ]; then
        SNAP_TYPE="other"
        SNAP_ID="OTHER"
    fi
}

ops_lock_snapshot_live() {
    [ -n "$SNAP_PID" ] && [ -n "$SNAP_START" ] || return 1
    _olsl_live="$(proc_identity "$SNAP_PID" 2>/dev/null || true)"
    [ -n "$_olsl_live" ] && [ "$_olsl_live" = "$SNAP_START" ]
}

ops_lock_acquire() {
    _ola_op=$1
    if [ -n "${PSIPHON_LOCK_HELD:-}" ] && [ "${PSIPHON_LOCK_HELD:-0}" != "0" ]; then
        if [ -L "$OPS_LOCK" ] && \
           [ "$(readlink "$OPS_LOCK" 2>/dev/null || true)" = "$PSIPHON_LOCK_HELD" ]; then
            return 0
        fi
        PSIPHON_LOCK_HELD=0
    fi
    OPS_LOCK_OWNED=0
    mkdir -p "$TMPBASE" 2>/dev/null || true
    _ola_wait=${PSIPHON_LOCK_WAIT_SEC:-0}
    case "$_ola_wait" in ''|*[!0-9]*) _ola_wait=0 ;; esac
    _ola_deadline=$(( $(date +%s) + _ola_wait ))
    _olga_deadline=$(( $(date +%s) + 10 ))
    _ola_reap_try=0
    _ola_pub_try=0
    _ola_self="$(proc_identity "$$" 2>/dev/null || printf 'alive')"
    _ola_tok="$$|$_ola_self|$_ola_op"
    while :; do
        ops_lock_gate_enter
        _ola_gate_rc=$?
        if [ "$_ola_gate_rc" -ne 0 ]; then
            if [ "$_ola_gate_rc" -eq 2 ]; then
                printf '%s: another operation is already running; try again later\n' \
                    "$PSIPHON_LOCK_LABEL" >&2
            else
                printf '%s: cannot acquire operation lock gate in %s\n' \
                    "$PSIPHON_LOCK_LABEL" "$TMPBASE" >&2
            fi
            return 1
        fi

        # Clean up legacy/stale reaper markers only inside the gate.
        if [ -e "$OPS_LOCK.reap" ] || [ -L "$OPS_LOCK.reap" ]; then
            ops_lock_snapshot_at "$OPS_LOCK.reap"
            if ops_lock_snapshot_live; then
                ops_lock_gate_leave
                _ola_reap_try=$((_ola_reap_try + 1))
                if [ "$_ola_reap_try" -ge 30 ]; then
                    printf '%s: cannot acquire operation lock %s (another recovery is running)\n' \
                        "$PSIPHON_LOCK_LABEL" "$OPS_LOCK" >&2
                    return 1
                fi
                sleep 1 &
                wait $! 2>/dev/null || true
                continue
            fi
            rm -rf "$OPS_LOCK.reap" 2>/dev/null || true
        fi
        _ola_reap_try=0

        ops_lock_snapshot_at "$OPS_LOCK"
        _ola_stale_type=$SNAP_TYPE
        _ola_stale_id=$SNAP_ID
        if [ "$_ola_stale_type" != "missing" ] && ops_lock_snapshot_live; then
            _ola_owner_pid=$SNAP_PID
            _ola_owner_op=${SNAP_OP:-operation}
            ops_lock_gate_leave
            if [ "$_ola_wait" -gt 0 ] && [ "$(date +%s)" -lt "$_ola_deadline" ]; then
                sleep 1 &
                wait $! 2>/dev/null || true
                continue
            fi
            printf '%s: another operation is already running (PID %s, %s); try again later\n' \
                "$PSIPHON_LOCK_LABEL" "$_ola_owner_pid" "$_ola_owner_op" >&2
            return 1
        fi
        if [ "$_ola_stale_type" != "missing" ]; then
            _ola_stale_ok=0
            ops_lock_snapshot_at "$OPS_LOCK"
            if [ "$SNAP_TYPE" = "$_ola_stale_type" ] && \
               [ "$SNAP_ID" = "$_ola_stale_id" ] && ! ops_lock_snapshot_live; then
                _ola_stale_ok=1
            fi
            if [ "$_ola_stale_ok" = 1 ]; then
                rm -rf "$OPS_LOCK" 2>/dev/null || true
            fi
            if [ -e "$OPS_LOCK" ] || [ -L "$OPS_LOCK" ]; then
                ops_lock_gate_leave
                continue
            fi
        fi
        if ln -s "$_ola_tok" "$OPS_LOCK" 2>/dev/null; then
            OPS_LOCK_TOKEN="$_ola_tok"
            OPS_LOCK_OWNED=1
            PSIPHON_LOCK_HELD="$_ola_tok"
            export PSIPHON_LOCK_HELD
            ops_lock_gate_leave
            return 0
        fi
        ops_lock_gate_leave
        _ola_pub_try=$((_ola_pub_try + 1))
        if [ "$_ola_pub_try" -ge 10 ]; then
            printf '%s: cannot acquire operation lock %s\n' \
                "$PSIPHON_LOCK_LABEL" "$OPS_LOCK" >&2
            return 1
        fi
    done
}

ops_lock_release() {
    if [ "$OPS_LOCK_OWNED" = "1" ]; then
        _olr_cur=""
        if [ -L "$OPS_LOCK" ]; then
            _olr_cur="$(readlink "$OPS_LOCK" 2>/dev/null || true)"
        fi
        if [ -n "$OPS_LOCK_TOKEN" ] && [ "$_olr_cur" = "$OPS_LOCK_TOKEN" ]; then
            rm -f "$OPS_LOCK" 2>/dev/null || true
        fi
        OPS_LOCK_OWNED=0
        unset PSIPHON_LOCK_HELD 2>/dev/null || true
    fi
    return 0
}

usage() {
    cat <<'EOF'
usage: uninstall.sh [options]
  --yes           do not ask for confirmation
  --keep-config   keep settings.conf and Psiphon data directories for default and all named/archived instances
  --help          show this help
Without --keep-config, every file, setting, datastore, log, PID and process
created by psiphon-keenetic is removed.
EOF
}

usage_error() {
    printf 'uninstall.sh: %s\n' "$*" >&2
    usage >&2
    exit 2
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --yes) YES=1; shift ;;
        --keep-config) KEEP_CONFIG=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage_error "unknown argument: $1" ;;
    esac
done

if [ -z "${PSIPHON_ROOT:-}" ]; then
    _u_uid="$(id -u 2>/dev/null || true)"
    if [ "$_u_uid" != "0" ]; then
        printf 'uninstall.sh: must be run as root (id -u = %s)\n' "${_u_uid:-unknown}" >&2
        exit 1
    fi
fi

# List every live process that belongs to this installation by exact argv-token
# ownership (stable /opt/sbin/<name> or versioned /opt/lib/psiphon/... paths),
# including orphans without PID files. Substring mentions in unrelated command
# lines never match, and the invoking shell is excluded.
collect_project_pids() {
    if [ -d /proc ]; then
        for _cp_dir in /proc/[0-9]*; do
            [ -d "$_cp_dir" ] || continue
            _cp_pid=${_cp_dir#/proc/}
            case "$_cp_pid" in ''|*[!0-9]*) continue ;; esac
            [ "$_cp_pid" = "$$" ] && continue
            if cmd_matches_any_project "$_cp_pid"; then
                printf '%s\n' "$_cp_pid"
            fi
        done | sort -u
        return 0
    fi
    ps -eo pid=,args= 2>/dev/null | awk -v p="$PREFIX" -v rp="$REAL_PREFIX" '
function known(n) {
    return n == "psiphon-supervisor" || n == "psiphon-watchdogd" || \
           n == "psiphon-watchdog" || n == "psiphon-run" || \
           n == "psiphon-tunnel-core" || \
           n == "psiphon-check-youtube" || n == "psiphon-check-gemini" || \
           n == "psiphon-check-custom" || n == "psiphon-ndm" || \
           n == "psiphon-probe"
}
function projpath(t, sp, lp, rest, slash, ver, tail) {
    if (index(t, sp) == 1) return known(substr(t, length(sp) + 1))
    if (index(t, lp) == 1) {
        rest = substr(t, length(lp) + 1)
        slash = index(rest, "/")
        if (slash <= 1) return 0
        ver = substr(rest, 1, slash - 1)
        tail = substr(rest, slash + 1)
        if (ver == "." || ver == ".." || index(ver, "/") > 0) return 0
        if (index(tail, "sbin/") != 1) return 0
        return known(substr(tail, 6))
    }
    return 0
}
function proj(t) {
    return projpath(t, p "/sbin/", p "/lib/psiphon/") || \
           projpath(t, rp "/sbin/", rp "/lib/psiphon/")
}
function is_shell(t) {
    return t ~ /(^|\/)(sh|dash|ash|ksh)$/ || t ~ /(^|\/)busybox$/
}
        {
            pid = $1
            if (proj($2)) { print pid; next }
            if (is_shell($2) && proj($3)) { print pid; next }
            if ($2 ~ /(^|\/)busybox$/ && $3 == "sh" && proj($4)) { print pid; next }
        }
    ' | while IFS= read -r _cp_pid; do
        case "$_cp_pid" in ''|*[!0-9]*) continue ;; esac
        [ "$_cp_pid" = "$$" ] && continue
        printf '%s\n' "$_cp_pid"
    done | sort -u
}

UN_SURVIVING_PIDS=""

# Stop and, if needed, force-kill every matching process. Returns 1 if any
# matching PID survives all rounds, recording surviving PIDs in UN_SURVIVING_PIDS.
kill_all_project_processes() {
    UN_SURVIVING_PIDS=""
    _ka_round=0
    while [ "$_ka_round" -lt 3 ]; do
        _ka_round=$((_ka_round + 1))
        _ka_pids="$(collect_project_pids)"
        [ -n "$_ka_pids" ] || return 0
        for _ka_pid in $_ka_pids; do
            cmd_matches_any_project "$_ka_pid" || continue
            if [ "$_ka_round" -eq 1 ]; then
                kill -TERM "$_ka_pid" 2>/dev/null || true
            else
                kill -KILL "$_ka_pid" 2>/dev/null || true
            fi
        done
        if [ "$_ka_round" -eq 1 ]; then
            _ka_i=0
            while [ "$_ka_i" -lt 5 ]; do
                sleep 1
                _ka_i=$((_ka_i + 1))
                _ka_pids="$(collect_project_pids)"
                [ -n "$_ka_pids" ] || return 0
            done
        else
            sleep 1
        fi
    done
    _ka_pids="$(collect_project_pids)"
    if [ -n "$_ka_pids" ]; then
        UN_SURVIVING_PIDS="$(printf '%s' "$_ka_pids" | tr '\n' ' ' | sed 's/^ *//; s/ *$//')"
        return 1
    fi
    return 0
}

confirm_uninstall() {
    [ "$YES" = 1 ] && return 0
    if ! ( : < /dev/tty > /dev/tty ) 2>/dev/null; then
        printf 'uninstall.sh: confirmation needs /dev/tty; re-run with --yes\n' >&2
        return 1
    fi
    exec 3</dev/tty 4>/dev/tty || return 1
    if [ "${UI_RICH:-0}" = 1 ]; then
        ui_card_begin "Uninstall psiphon-keenetic"
        ui_card_text "Removes all binaries, config, settings, Psiphon data, logs and runtime files."
        ui_card_text "The operation is not reversible."
        ui_card_end
        printf '\n' >&4
    fi
    printf "uninstall.sh: remove psiphon-keenetic completely? Type 'yes' to continue: " >&4
    _cu_reply=""
    if ! IFS= read -r _cu_reply <&3; then
        printf '\n' >&4 2>/dev/null || true
        exec 3<&- 4>&-
        printf 'uninstall.sh: uninstall aborted\n' >&2
        return 1
    fi
    printf '\n' >&4 2>/dev/null || true
    exec 3<&- 4>&-
    _cu_reply="${_cu_reply%"$CR"}"
    if [ "$_cu_reply" != "yes" ]; then
        printf "uninstall.sh: uninstall aborted (confirmation was not 'yes')\n" >&2
        return 1
    fi
    return 0
}

remove_temp_leftovers() {
    for _rt_path in \
        "$TMPBASE"/psiphon-install.* \
        "$TMPBASE"/psiphon-update.*; do
        if [ -e "$_rt_path" ] || [ -L "$_rt_path" ]; then
            rm -rf "$_rt_path" 2>/dev/null || true
        fi
    done
}

un_valid_instance_name() {
    case "${1:-}" in
        ''|default|all|current|tmp|instances|*[!a-z0-9_-]*|-*|_*|.*) return 1 ;;
    esac
    [ "${#1}" -le 24 ]
}

un_validate_profile_container() {
    _uvpc_base=$1
    _uvpc_kind=$2
    [ ! -L "$_uvpc_base" ] || {
        printf 'uninstall.sh: cannot preserve profiles with --keep-config (unexpected symlink %s); uninstall cancelled\n' "$_uvpc_base" >&2
        return 1
    }
    if [ ! -d "$_uvpc_base" ]; then
        if [ -e "$_uvpc_base" ]; then
            printf 'uninstall.sh: cannot preserve profiles with --keep-config (unexpected path %s); uninstall cancelled\n' "$_uvpc_base" >&2
            return 1
        fi
        return 0
    fi
    if [ ! -r "$_uvpc_base" ] || [ ! -x "$_uvpc_base" ]; then
        printf 'uninstall.sh: cannot inspect %s for --keep-config; uninstall cancelled\n' "$_uvpc_base" >&2
        return 1
    fi
    for _uvpc_item in "$_uvpc_base"/* "$_uvpc_base"/.[!.]* "$_uvpc_base"/..?*; do
        [ -e "$_uvpc_item" ] || [ -L "$_uvpc_item" ] || continue
        _uvpc_name=${_uvpc_item##*/}
        if [ -L "$_uvpc_item" ] || [ ! -d "$_uvpc_item" ]; then
            printf 'uninstall.sh: cannot preserve profiles with --keep-config (unsafe entry %s); uninstall cancelled\n' "$_uvpc_item" >&2
            return 1
        fi
        if ! un_valid_instance_name "$_uvpc_name"; then
            printf 'uninstall.sh: cannot preserve profiles with --keep-config (invalid profile directory %s); uninstall cancelled\n' "$_uvpc_item" >&2
            return 1
        fi
        if [ ! -r "$_uvpc_item" ] || [ ! -x "$_uvpc_item" ]; then
            printf 'uninstall.sh: cannot inspect %s for --keep-config; uninstall cancelled\n' "$_uvpc_item" >&2
            return 1
        fi
        if [ "$_uvpc_kind" = "etc" ]; then
            if [ -L "$_uvpc_item/settings.conf" ] || { [ -e "$_uvpc_item/settings.conf" ] && [ ! -f "$_uvpc_item/settings.conf" ]; }; then
                printf 'uninstall.sh: cannot preserve profiles with --keep-config (unsafe settings %s/settings.conf); uninstall cancelled\n' "$_uvpc_item" >&2
                return 1
            fi
        else
            if [ -L "$_uvpc_item/data" ] || { [ -e "$_uvpc_item/data" ] && [ ! -d "$_uvpc_item/data" ]; }; then
                printf 'uninstall.sh: cannot preserve profiles with --keep-config (unsafe datastore %s/data); uninstall cancelled\n' "$_uvpc_item" >&2
                return 1
            fi
        fi
    done
    return 0
}

can_keep_all_configs() {
    if [ -L "$SETTINGS_DIR" ] || [ -L "$VAR_DIR" ] || [ -L "$SETTINGS" ] || [ -L "$DATA_DIR" ]; then
        printf 'uninstall.sh: cannot preserve profiles with --keep-config (unexpected symlink in config/data path); uninstall cancelled\n' >&2
        return 1
    fi
    un_validate_profile_container "$SETTINGS_DIR/instances" "etc" || return 1
    un_validate_profile_container "$SETTINGS_DIR/.saved-instances" "etc" || return 1
    un_validate_profile_container "$VAR_DIR/instances" "var" || return 1
    un_validate_profile_container "$VAR_DIR/.saved-instances" "var" || return 1
    return 0
}

prune_preserved_container() {
    _ppc_base=$1
    _ppc_kind=$2
    [ -d "$_ppc_base" ] && [ ! -L "$_ppc_base" ] || return 0
    for _ppc_dir in "$_ppc_base"/* "$_ppc_base"/.[!.]* "$_ppc_base"/..?*; do
        [ -e "$_ppc_dir" ] || [ -L "$_ppc_dir" ] || continue
        if [ -L "$_ppc_dir" ] || [ ! -d "$_ppc_dir" ]; then
            rm -rf "$_ppc_dir" 2>/dev/null || true
            continue
        fi
        for _ppc_f in "$_ppc_dir"/* "$_ppc_dir"/.[!.]* "$_ppc_dir"/..?*; do
            [ -e "$_ppc_f" ] || [ -L "$_ppc_f" ] || continue
            if [ "$_ppc_kind" = "etc" ]; then
                if [ "$_ppc_f" = "$_ppc_dir/settings.conf" ] && [ -f "$_ppc_f" ] && [ ! -L "$_ppc_f" ]; then
                    continue
                fi
            else
                if [ "$_ppc_f" = "$_ppc_dir/data" ] && [ -d "$_ppc_f" ] && [ ! -L "$_ppc_f" ]; then
                    continue
                fi
            fi
            rm -rf "$_ppc_f" 2>/dev/null || true
        done
        rmdir "$_ppc_dir" 2>/dev/null || true
    done
    rmdir "$_ppc_base" 2>/dev/null || true
    return 0
}

verify_preserved_container_clean() {
    _vpcc_base=$1
    _vpcc_kind=$2
    [ -d "$_vpcc_base" ] || return 0
    for _vpcc_dir in "$_vpcc_base"/* "$_vpcc_base"/.[!.]* "$_vpcc_base"/..?*; do
        [ -e "$_vpcc_dir" ] || [ -L "$_vpcc_dir" ] || continue
        if [ -L "$_vpcc_dir" ] || [ ! -d "$_vpcc_dir" ]; then
            _leftovers="$_leftovers $_vpcc_dir"
            continue
        fi
        for _vpcc_f in "$_vpcc_dir"/* "$_vpcc_dir"/.[!.]* "$_vpcc_dir"/..?*; do
            [ -e "$_vpcc_f" ] || [ -L "$_vpcc_f" ] || continue
            if [ "$_vpcc_kind" = "etc" ]; then
                if [ "$_vpcc_f" = "$_vpcc_dir/settings.conf" ] && [ -f "$_vpcc_f" ] && [ ! -L "$_vpcc_f" ]; then
                    continue
                fi
            else
                if [ "$_vpcc_f" = "$_vpcc_dir/data" ] && [ -d "$_vpcc_f" ] && [ ! -L "$_vpcc_f" ]; then
                    continue
                fi
            fi
            _leftovers="$_leftovers $_vpcc_f"
        done
    done
    return 0
}

un_find_ndmc() {
    UN_NDMC_BIN=""
    if [ -n "${PSIPHON_NDMC_BIN:-}" ]; then
        if [ -x "$PSIPHON_NDMC_BIN" ]; then
            UN_NDMC_BIN="$PSIPHON_NDMC_BIN"
            return 0
        fi
        return 1
    fi
    if _ufn_b="$(command -v ndmc 2>/dev/null)" && [ -x "$_ufn_b" ]; then
        UN_NDMC_BIN="$_ufn_b"
        return 0
    fi
    for _ufn_p in /usr/bin/ndmc /bin/ndmc /sbin/ndmc; do
        if [ -x "$_ufn_p" ]; then
            UN_NDMC_BIN="$_ufn_p"
            return 0
        fi
    done
    return 1
}

check_live_ndm_bindings() {
    un_find_ndmc || return 0
    _ulnb_to="${PSIPHON_NDMC_TIMEOUT:-15}"
    case "$_ulnb_to" in ''|*[!0-9]*|0*) _ulnb_to=15 ;; esac
    [ "$_ulnb_to" -le 120 ] 2>/dev/null || _ulnb_to=120
    mkdir -p "$TMPBASE" 2>/dev/null || true
    _ulnb_tmp="$(umask 077; mktemp "$TMPBASE/psiphon-ndm-chk.XXXXXX" 2>/dev/null)" || {
        printf 'uninstall.sh: cannot create temp file to inspect Keenetic NDM running-config\n' >&2
        return 1
    }
    _ulnb_rc=0
    if command -v timeout >/dev/null 2>&1; then
        timeout "$_ulnb_to" "$UN_NDMC_BIN" -c "show running-config" > "$_ulnb_tmp" 2>/dev/null || _ulnb_rc=$?
    else
        "$UN_NDMC_BIN" -c "show running-config" > "$_ulnb_tmp" 2>/dev/null &
        _ulnb_pid=$!
        _ulnb_w=0
        while pid_alive "$_ulnb_pid" && [ "$_ulnb_w" -lt "$_ulnb_to" ]; do
            sleep 1 &
            wait $! 2>/dev/null || true
            _ulnb_w=$((_ulnb_w + 1))
        done
        if pid_alive "$_ulnb_pid"; then
            kill -TERM "$_ulnb_pid" 2>/dev/null || true
            sleep 1 &
            wait $! 2>/dev/null || true
            kill -KILL "$_ulnb_pid" 2>/dev/null || true
            wait "$_ulnb_pid" 2>/dev/null || true
            _ulnb_rc=124
        else
            wait "$_ulnb_pid" 2>/dev/null || _ulnb_rc=$?
        fi
    fi
    if [ "$_ulnb_rc" -ne 0 ] || [ ! -s "$_ulnb_tmp" ]; then
        rm -f "$_ulnb_tmp" 2>/dev/null || true
        printf 'uninstall.sh: cannot inspect Keenetic NDM running-config via %s (rc=%s); refusing uninstall to avoid orphaning a legacy ProxyN binding\n' "$UN_NDMC_BIN" "$_ulnb_rc" >&2
        return 1
    fi
    _ulnb_res="$(awk '
        BEGIN { cur = ""; bad = 0; hits = "" }
        /Command::Base error|Network::Interface::Base error|cannot connect to ndm|Unable to connect/ { bad = 1 }
        /^interface Proxy[0-9]+[[:space:]]*$/ {
            cur = $2
            next
        }
        /^[^[:space:]]/ {
            cur = ""
            next
        }
        cur != "" && /^[[:space:]]+description[[:space:]]+/ {
            line = $0
            sub(/^[[:space:]]+description[[:space:]]+/, "", line)
            sub(/[[:space:]]+$/, "", line)
            if (substr(line, 1, 1) == "\"" && substr(line, length(line), 1) == "\"" && length(line) >= 2) {
                line = substr(line, 2, length(line) - 2)
            }
            if (index(line, "psiphon-keenetic (") == 1 && substr(line, length(line), 1) == ")") {
                iname = substr(line, 19, length(line) - 19)
                if (iname ~ /^[a-z0-9_-]+$/) {
                    hits = (hits == "" ? cur "(" iname ")" : hits " " cur "(" iname ")")
                }
            }
        }
        END {
            if (bad) { print "ERR"; exit 2 }
            if (hits != "") { print hits; exit 3 }
            exit 0
        }
    ' "$_ulnb_tmp" 2>/dev/null)"
    _ulnb_arc=$?
    rm -f "$_ulnb_tmp" 2>/dev/null || true
    if [ "$_ulnb_arc" -eq 3 ]; then
        printf 'uninstall.sh: active Keenetic NDM Proxy binding detected in running-config (%s); detach any Keenetic routing policy and run psiphon [-i <name>] ndm remove --yes first\n' "$_ulnb_res" >&2
        return 1
    fi
    if [ "$_ulnb_arc" -ne 0 ]; then
        printf 'uninstall.sh: Keenetic NDM running-config scan returned an error; refusing uninstall to avoid orphaning a legacy ProxyN binding\n' >&2
        return 1
    fi
    return 0
}

check_ndm_bindings() {
    for _cnb_m in \
        "$SETTINGS_DIR/ndm.interface" \
        "$SETTINGS_DIR/instances"/*/ndm.interface \
        "$SETTINGS_DIR/.saved-instances"/*/ndm.interface; do
        if [ -e "$_cnb_m" ] || [ -L "$_cnb_m" ]; then
            printf 'uninstall.sh: active Keenetic NDM Proxy binding marker detected (%s); detach any Keenetic routing policy and run psiphon [-i <name>] ndm remove --yes first\n' "$_cnb_m" >&2
            return 1
        fi
    done
    check_live_ndm_bindings || return 1
    return 0
}

check_ndm_bindings || exit 1
if [ "$KEEP_CONFIG" = 1 ]; then
    can_keep_all_configs || exit 2
fi

confirm_uninstall || exit 1

trap 'ops_lock_release' 0
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
ops_lock_acquire "uninstall" || exit 1

check_ndm_bindings || exit 1
if [ "$KEEP_CONFIG" = 1 ]; then
    can_keep_all_configs || exit 2
fi

# 1. Stop the service through the installed init script if it still exists,
#    then sweep any remaining project process (including untracked orphans).
#    Fail closed BEFORE removing any files if any project process survives.
if [ -x "$INIT_DEST" ]; then
    (unset PSIPHON_INSTANCE; "$INIT_DEST" stop </dev/null >/dev/null 2>&1) || true
fi
if ! kill_all_project_processes; then
    printf 'uninstall.sh: cannot stop running project process(es) (PID %s); aborting uninstall before removing files\n' "$UN_SURVIVING_PIDS" >&2
    exit 1
fi

# 2. Remove stable entrypoints and all project-owned data/state paths.
rm -f "$BIN_DIR/psiphon" \
    "$SBIN_DIR/psiphon-run" \
    "$SBIN_DIR/psiphon-supervisor" \
    "$SBIN_DIR/psiphon-watchdog" \
    "$SBIN_DIR/psiphon-watchdogd" \
    "$SBIN_DIR/psiphon-check-youtube" \
    "$SBIN_DIR/psiphon-check-gemini" \
    "$SBIN_DIR/psiphon-check-custom" \
    "$SBIN_DIR/psiphon-ndm" \
    "$SBIN_DIR/psiphon-probe" \
    "$SBIN_DIR/psiphon-tunnel-core" \
    "$INIT_DEST" \
    "$TEMPLATE_LINK" \
    "$CONFIG_FILE" 2>/dev/null || true
rm -rf "$LIB_DIR" "$TMPBASE/psiphon" 2>/dev/null || true
remove_temp_leftovers

if [ "$KEEP_CONFIG" = 1 ]; then
    if [ -d "$SETTINGS_DIR" ]; then
        prune_preserved_container "$SETTINGS_DIR/instances" "etc"
        prune_preserved_container "$SETTINGS_DIR/.saved-instances" "etc"
        for _u_e in "$SETTINGS_DIR"/* "$SETTINGS_DIR"/.[!.]* "$SETTINGS_DIR"/..?*; do
            if [ -e "$_u_e" ] || [ -L "$_u_e" ]; then
                if [ "$_u_e" = "$SETTINGS" ] && [ -f "$SETTINGS" ] && [ ! -L "$SETTINGS" ]; then
                    continue
                fi
                if [ "$_u_e" = "$SETTINGS_DIR/instances" ] && [ -d "$_u_e" ] && [ ! -L "$_u_e" ]; then
                    continue
                fi
                if [ "$_u_e" = "$SETTINGS_DIR/.saved-instances" ] && [ -d "$_u_e" ] && [ ! -L "$_u_e" ]; then
                    continue
                fi
                rm -rf "$_u_e" 2>/dev/null || true
            fi
        done
    fi
    if [ -d "$VAR_DIR" ]; then
        prune_preserved_container "$VAR_DIR/instances" "var"
        prune_preserved_container "$VAR_DIR/.saved-instances" "var"
        for _u_e in "$VAR_DIR"/* "$VAR_DIR"/.[!.]* "$VAR_DIR"/..?*; do
            if [ -e "$_u_e" ] || [ -L "$_u_e" ]; then
                if [ "$_u_e" = "$DATA_DIR" ] && [ -d "$DATA_DIR" ] && [ ! -L "$DATA_DIR" ]; then
                    continue
                fi
                if [ "$_u_e" = "$VAR_DIR/instances" ] && [ -d "$_u_e" ] && [ ! -L "$_u_e" ]; then
                    continue
                fi
                if [ "$_u_e" = "$VAR_DIR/.saved-instances" ] && [ -d "$_u_e" ] && [ ! -L "$_u_e" ]; then
                    continue
                fi
                rm -rf "$_u_e" 2>/dev/null || true
            fi
        done
    fi
else
    rm -rf "$SETTINGS_DIR" "$VAR_DIR" 2>/dev/null || true
fi

# 3. Prune now-empty directories we may have created. rmdir is safe: shared
#    Entware directories stay when they contain anything else.
rmdir "$PREFIX/etc/init.d" 2>/dev/null || true
rmdir "$PREFIX/var/lib" 2>/dev/null || true
rmdir "$PREFIX/var" 2>/dev/null || true
rmdir "$PREFIX/etc" 2>/dev/null || true
rmdir "$PREFIX/lib" 2>/dev/null || true
rmdir "$PREFIX/sbin" 2>/dev/null || true
rmdir "$PREFIX/bin" 2>/dev/null || true

# 4. Final sweep in case a lingering process wrote runtime files while paths
#    were being removed, then verify that nothing is left.
if ! kill_all_project_processes; then
    printf 'uninstall.sh: project process(es) still running after uninstall sweep (PID %s); uninstall incomplete\n' "$UN_SURVIVING_PIDS" >&2
    exit 1
fi
rm -rf "$TMPBASE/psiphon" 2>/dev/null || true
remove_temp_leftovers

_leftovers=""
for _lv_path in \
    "$BIN_DIR/psiphon" \
    "$SBIN_DIR/psiphon-run" \
    "$SBIN_DIR/psiphon-supervisor" \
    "$SBIN_DIR/psiphon-watchdog" \
    "$SBIN_DIR/psiphon-watchdogd" \
    "$SBIN_DIR/psiphon-check-youtube" \
    "$SBIN_DIR/psiphon-check-gemini" \
    "$SBIN_DIR/psiphon-check-custom" \
    "$SBIN_DIR/psiphon-ndm" \
    "$SBIN_DIR/psiphon-probe" \
    "$SBIN_DIR/psiphon-tunnel-core" \
    "$INIT_DEST" \
    "$LIB_DIR" \
    "$TMPBASE/psiphon"; do
    if [ -e "$_lv_path" ] || [ -L "$_lv_path" ]; then
        _leftovers="$_leftovers $_lv_path"
    fi
done
if [ "$KEEP_CONFIG" = 1 ]; then
    if [ -d "$SETTINGS_DIR" ]; then
        for _lv_e in "$SETTINGS_DIR"/* "$SETTINGS_DIR"/.[!.]* "$SETTINGS_DIR"/..?*; do
            if [ -e "$_lv_e" ] || [ -L "$_lv_e" ]; then
                if [ "$_lv_e" = "$SETTINGS" ] && [ -f "$SETTINGS" ] && [ ! -L "$SETTINGS" ]; then
                    continue
                fi
                if [ "$_lv_e" = "$SETTINGS_DIR/instances" ] && [ -d "$_lv_e" ] && [ ! -L "$_lv_e" ]; then
                    verify_preserved_container_clean "$_lv_e" "etc"
                    continue
                fi
                if [ "$_lv_e" = "$SETTINGS_DIR/.saved-instances" ] && [ -d "$_lv_e" ] && [ ! -L "$_lv_e" ]; then
                    verify_preserved_container_clean "$_lv_e" "etc"
                    continue
                fi
                _leftovers="$_leftovers $_lv_e"
            fi
        done
    fi
    if [ -d "$VAR_DIR" ]; then
        for _lv_e in "$VAR_DIR"/* "$VAR_DIR"/.[!.]* "$VAR_DIR"/..?*; do
            if [ -e "$_lv_e" ] || [ -L "$_lv_e" ]; then
                if [ "$_lv_e" = "$DATA_DIR" ] && [ -d "$DATA_DIR" ] && [ ! -L "$DATA_DIR" ]; then
                    continue
                fi
                if [ "$_lv_e" = "$VAR_DIR/instances" ] && [ -d "$_lv_e" ] && [ ! -L "$_lv_e" ]; then
                    verify_preserved_container_clean "$_lv_e" "var"
                    continue
                fi
                if [ "$_lv_e" = "$VAR_DIR/.saved-instances" ] && [ -d "$_lv_e" ] && [ ! -L "$_lv_e" ]; then
                    verify_preserved_container_clean "$_lv_e" "var"
                    continue
                fi
                _leftovers="$_leftovers $_lv_e"
            fi
        done
    fi
else
    for _lv_path in "$SETTINGS_DIR" "$VAR_DIR"; do
        if [ -e "$_lv_path" ] || [ -L "$_lv_path" ]; then
            _leftovers="$_leftovers $_lv_path"
        fi
    done
fi
_lv_pids="$(collect_project_pids)"
if [ -n "$_lv_pids" ]; then
    _leftovers="$_leftovers processes:$_lv_pids"
fi

if [ -n "$_leftovers" ]; then
    printf 'uninstall.sh: removal incomplete, leftovers:%s\n' "$_leftovers" >&2
    exit 1
fi

if [ "$KEEP_CONFIG" = 1 ]; then
    if [ -d "$SETTINGS_DIR/instances" ] || [ -d "$SETTINGS_DIR/.saved-instances" ]; then
        printf 'psiphon-keenetic uninstalled (kept %s, %s, and all named/archived instance configs and datastores)\n' "$SETTINGS" "$DATA_DIR"
    else
        printf 'psiphon-keenetic uninstalled (kept %s and %s)\n' "$SETTINGS" "$DATA_DIR"
    fi
else
    printf 'psiphon-keenetic uninstalled completely: no files, configs, logs or processes remain\n'
fi
exit 0
