#!/bin/sh
# shellcheck disable=SC2086  # intentional word splitting of fixed token lists
# shellcheck disable=SC2329  # cleanup is invoked via trap
# psiphon-keenetic installer / updater (POSIX sh, works via "curl ... | sh").
#
#   sh install.sh [--region CC|auto] [--socks-port N] [--http-port N]
#                 [--no-watchdog] [--version X] [--update] [--force]
#
# Installs a release archive under /opt/lib/psiphon/<version> and points
# stable absolute symlinks at it. Test hook: PSIPHON_ROOT relocates /opt and
# /tmp. PSIPHON_REPO / PSIPHON_RELEASE_BASE_URL override the download origin.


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
DEFAULT_REPO="DaMistic727/psiphon-keenetic"
REPO="${PSIPHON_REPO:-$DEFAULT_REPO}"
RELEASE_BASE_URL="${PSIPHON_RELEASE_BASE_URL:-https://github.com/$REPO/releases}"
RELEASE_BASE_URL="${RELEASE_BASE_URL%/}"

ROOT="${PSIPHON_ROOT:-}"
ROOT="${ROOT%/}"
PREFIX="$ROOT/opt"
TMPBASE="$ROOT/tmp"
LIB_DIR="$PREFIX/lib/psiphon"
CURRENT_FILE="$LIB_DIR/current"
BIN_DIR="$PREFIX/bin"
SBIN_DIR="$PREFIX/sbin"
INIT_DEST="$PREFIX/etc/init.d/S99psiphon"
SETTINGS_DIR="$PREFIX/etc/psiphon"
SETTINGS="$SETTINGS_DIR/settings.conf"
TEMPLATE_LINK="$SETTINGS_DIR/psiphon.config.in"
CONFIG_FILE="$SETTINGS_DIR/psiphon.config"
DATA_DIR="$PREFIX/var/lib/psiphon/data"
RUN_DIR="$TMPBASE/psiphon/run"
SUP_PID_FILE="$RUN_DIR/supervisor.pid"
CLIENT_PID_FILE="$RUN_DIR/client.pid"
STATE_FILE="$RUN_DIR/supervisor.state"
NET_TCP_FILE="${PSIPHON_NET_TCP_FILE:-/proc/net/tcp}"
NET_TCP6_FILE="${PSIPHON_NET_TCP6_FILE:-/proc/net/tcp6}"

CR="$(printf '\r')"
HEALTH_TMP_DIR="$TMPBASE"

WORK_DIR=""
STAGE_DIR=""
STAGED_PROBE_BIN=""
OLD_BACKUP=""
CURL_PID=""
RUN_CREATED_LIB=0
TRANSACTION_FILE="$LIB_DIR/.transaction"
SETTINGS_SNAPSHOT_FILE="$LIB_DIR/.settings.prev"
TXN_OP="update"
TXN_PHASE="prepared"
TXN_FROM=""
TXN_TO=""
TXN_BACKUP=""
TXN_WAS_RUNNING="0"
TXN_FRESH="0"
TXN_SETTINGS_EXISTED="1"
TXN_DATA_EXISTED="1"
TXN_SETTINGS_SNAPSHOT="0"
SHOULD_START=0
PREV_VER=""

OPS_LOCK="$TMPBASE/psiphon.ops.lock"
OPS_LOCK_OWNED=0
OPS_LOCK_TOKEN=""
PSIPHON_LOCK_LABEL="${PSIPHON_LOCK_LABEL:-install.sh}"

REAL_PREFIX="$PREFIX"
if [ -d "$PREFIX" ]; then
    _inst_real="$(CDPATH='' cd -P "$PREFIX" 2>/dev/null && pwd)" || _inst_real=""
    [ -n "$_inst_real" ] && REAL_PREFIX="$_inst_real"
fi

read_pid() {
    _rp=""
    [ -r "$1" ] || return 1
    IFS= read -r _rp < "$1" || [ -n "$_rp" ] || {
        _rp=""
        return 1
    }
    case "$_rp" in
        ''|*[!0-9]*)
            _rp=""
            return 1
            ;;
    esac
    return 0
}

pid_alive() {
    _pa_pid=$1
    case "$_pa_pid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    kill -0 "$_pa_pid" 2>/dev/null || return 1
    if [ -r "/proc/$_pa_pid/stat" ]; then
        _pa_state="$(sed 's/^.*) //' "/proc/$_pa_pid/stat" 2>/dev/null | cut -d' ' -f1)"
        [ -n "$_pa_state" ] || return 1
        [ "$_pa_state" != "Z" ] || return 1
    elif command -v ps >/dev/null 2>&1; then
        _pa_state="$(ps -o stat= -p "$_pa_pid" 2>/dev/null | tr -d ' ')"
        [ -n "$_pa_state" ] || return 1
        case "$_pa_state" in
            Z*) return 1 ;;
        esac
    fi
    return 0
}

read_token_file() {
    _rtf_val=""
    [ -r "$1" ] || return 1
    IFS= read -r _rtf_val < "$1" || [ -n "$_rtf_val" ] || {
        _rtf_val=""
        return 1
    }
    _rtf_val="${_rtf_val%"$CR"}"
    [ -n "$_rtf_val" ] || return 1
    printf '%s\n' "$_rtf_val"
}

pid_record_read() {
    REC_PID=""
    read_pid "$1" || return 1
    REC_PID=$_rp
    pid_alive "$REC_PID" || return 1
    if [ -r "$1.start" ]; then
        _prr_tok="$(read_token_file "$1.start" 2>/dev/null || true)"
        if [ -n "$_prr_tok" ]; then
            _prr_cur="$(proc_identity "$REC_PID" 2>/dev/null || true)"
            [ -n "$_prr_cur" ] && [ "$_prr_cur" = "$_prr_tok" ] || {
                REC_PID=""
                return 1
            }
        fi
    fi
    return 0
}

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

# >>> psiphon-health (generated from lib/health.sh; run tools/sync-health.sh) >>>
# Do not edit this block by hand. Canonical source is lib/health.sh.
# shellcheck disable=SC2034
# Canonical helper-backed local service readiness check.
#
# The RFC 1928 method negotiation lives ONLY in cmd/psiphon-probe
# (--mode socks5 / ops=socks5-check-v1). Shell callers validate the helper
# binary/version, enforce an outer watchdog (no timeout/nc/od/dd dependency),
# and parse its structured key=value diagnostics. Missing or incompatible
# helpers fail closed; they never count as a successful health check.
#
# Expected caller globals (optional): HEALTH_TMP_DIR, PSIPHON_PROBE_BIN.

HEALTH_PROBE_CAPABILITY="socks5-check-v1"
HEALTH_PROBE_VERIFIED=""
HEALTH_PROBE_BIN=""
HEALTH_PROBE_ERROR=""
HEALTH_SOCKS_VERDICT=""
HEALTH_SOCKS_DETAIL=""
HEALTH_SOCKS_STAGE=""
HEALTH_SOCKS_REASON=""
HEALTH_SOCKS_DURATION_MS=""

# Bounded --version probe: a damaged/hanging helper must not block readiness.
health_probe_version() {
    _hpv_path=$1
    _hpv_dir=${HEALTH_TMP_DIR:-${TMPBASE:-${TMPDIR:-/tmp}}}
    if [ ! -d "$_hpv_dir" ]; then
        mkdir -p "$_hpv_dir" 2>/dev/null || _hpv_dir=${TMPDIR:-/tmp}
    fi
    if ! _hpv_tmp="$(umask 077; mktemp "$_hpv_dir/psiphon-probe-ver.XXXXXX" 2>/dev/null)"; then
        return 1
    fi
    "$_hpv_path" --version > "$_hpv_tmp" 2>&1 &
    _hpv_pid=$!
    (
        sleep 3 &
        _hpv_sleep=$!
        trap 'kill "$_hpv_sleep" 2>/dev/null || true; exit 0' TERM INT HUP
        wait "$_hpv_sleep" 2>/dev/null || exit 0
        : > "${_hpv_tmp}.timeout" 2>/dev/null || true
        kill -TERM "$_hpv_pid" 2>/dev/null || true
        sleep 1 &
        _hpv_sleep=$!
        wait "$_hpv_sleep" 2>/dev/null || exit 0
        kill -KILL "$_hpv_pid" 2>/dev/null || true
        exit 0
    ) &
    _hpv_watch=$!
    _hpv_rc=0
    wait "$_hpv_pid" 2>/dev/null || _hpv_rc=$?
    kill -TERM "$_hpv_watch" 2>/dev/null || true
    wait "$_hpv_watch" 2>/dev/null || true
    if [ -e "${_hpv_tmp}.timeout" ]; then
        _hpv_rc=124
    fi
    _hpv_line=""
    if [ -r "$_hpv_tmp" ]; then
        IFS= read -r _hpv_line < "$_hpv_tmp" || _hpv_line=""
    fi
    rm -f "$_hpv_tmp" "${_hpv_tmp}.timeout" 2>/dev/null || true
    if [ -n "$_hpv_line" ]; then
        printf '%s\n' "$_hpv_line"
    fi
    return "$_hpv_rc"
}

health_probe_supports_socks5() {
    _hps_path=${1:-}
    [ -n "$_hps_path" ] || return 1
    [ -f "$_hps_path" ] && [ -x "$_hps_path" ] || return 1
    if [ "$HEALTH_PROBE_VERIFIED" = "$_hps_path" ]; then
        return 0
    fi
    _hps_out="$(health_probe_version "$_hps_path")" || _hps_out=""
    case "$_hps_out" in
        *"ops=${HEALTH_PROBE_CAPABILITY}"*)
            HEALTH_PROBE_VERIFIED="$_hps_path"
            return 0
            ;;
    esac
    return 1
}

# health_probe_find [candidate ...]
# Selects the first existing, executable, and socks5-check-v1 capable helper.
health_probe_find() {
    HEALTH_PROBE_BIN=""
    HEALTH_PROBE_ERROR=""
    for _hpf_c in "$@"; do
        [ -n "$_hpf_c" ] || continue
        if [ ! -e "$_hpf_c" ] && [ ! -L "$_hpf_c" ]; then
            continue
        fi
        if [ ! -f "$_hpf_c" ] || [ ! -x "$_hpf_c" ]; then
            HEALTH_PROBE_ERROR="helper-invalid"
            continue
        fi
        if health_probe_supports_socks5 "$_hpf_c"; then
            HEALTH_PROBE_BIN="$_hpf_c"
            HEALTH_PROBE_ERROR=""
            return 0
        fi
        HEALTH_PROBE_ERROR="helper-incompatible"
    done
    [ -n "$HEALTH_PROBE_ERROR" ] || HEALTH_PROBE_ERROR="helper-missing"
    return 1
}

health_probe_sanitize_detail() {
    _hpsd_raw=${1:-}
    printf '%s' "$_hpsd_raw" | tr -cd 'A-Za-z0-9._:-' | cut -c1-80
}

# health_socks5_check HELPER_PATH PORT [TIMEOUT_SEC]
# Returns 0 only for a verified RFC 1928 reply (VER=5, METHOD=00 no-auth).
# Returns 2 for a missing/incompatible helper or local invocation failure.
health_socks5_check() {
    _hsc_helper=${1:-}
    _hsc_port=${2:-}
    _hsc_timeout=${3:-2}
    HEALTH_SOCKS_VERDICT=""
    HEALTH_SOCKS_DETAIL=""
    HEALTH_SOCKS_STAGE=""
    HEALTH_SOCKS_REASON=""
    HEALTH_SOCKS_DURATION_MS=""

    case "$_hsc_port" in
        ''|*[!0-9]*|0*) _hsc_port_valid=0 ;;
        *) _hsc_port_valid=1 ;;
    esac
    if [ "$_hsc_port_valid" = 1 ]; then
        [ "$_hsc_port" -ge 1 ] 2>/dev/null && [ "$_hsc_port" -le 65535 ] 2>/dev/null || _hsc_port_valid=0
    fi
    if [ "$_hsc_port_valid" != 1 ]; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="invalid-socks-port"
        HEALTH_SOCKS_STAGE="config"
        HEALTH_SOCKS_REASON="invalid-port"
        return 2
    fi

    case "$_hsc_timeout" in
        ''|*[!0-9]*|0*) _hsc_timeout=2 ;;
    esac
    [ "$_hsc_timeout" -le 30 ] 2>/dev/null || _hsc_timeout=30

    if [ -z "$_hsc_helper" ] || { [ ! -e "$_hsc_helper" ] && [ ! -L "$_hsc_helper" ]; }; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="socks5-helper-missing"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="helper-missing"
        return 2
    fi
    if [ ! -f "$_hsc_helper" ] || [ ! -x "$_hsc_helper" ]; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="socks5-helper-invalid"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="helper-invalid"
        return 2
    fi
    if ! health_probe_supports_socks5 "$_hsc_helper"; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="socks5-helper-incompatible"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="helper-incompatible"
        return 2
    fi

    _hsc_dir=${HEALTH_TMP_DIR:-${TMPBASE:-${TMPDIR:-/tmp}}}
    if [ ! -d "$_hsc_dir" ]; then
        mkdir -p "$_hsc_dir" 2>/dev/null || _hsc_dir=${TMPDIR:-/tmp}
    fi
    if ! _hsc_out_tmp="$(umask 077; mktemp "$_hsc_dir/psiphon-health.XXXXXX" 2>/dev/null)"; then
        HEALTH_SOCKS_VERDICT="local-error"
        HEALTH_SOCKS_DETAIL="socks5-helper-temp-failed"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="temp-failed"
        return 2
    fi

    "$_hsc_helper" --mode socks5 --socks "127.0.0.1:$_hsc_port" --timeout "$_hsc_timeout" --kv \
        > "$_hsc_out_tmp" 2>&1 &
    _hsc_pid=$!
    _hsc_waited=0
    _hsc_limit=$((_hsc_timeout + 2))
    while kill -0 "$_hsc_pid" 2>/dev/null && [ "$_hsc_waited" -lt "$_hsc_limit" ]; do
        sleep 1 &
        wait $! 2>/dev/null || true
        _hsc_waited=$((_hsc_waited + 1))
    done
    _hsc_line=""
    if kill -0 "$_hsc_pid" 2>/dev/null; then
        kill -TERM "$_hsc_pid" 2>/dev/null || true
        sleep 1 &
        wait $! 2>/dev/null || true
        kill -KILL "$_hsc_pid" 2>/dev/null || true
        wait "$_hsc_pid" 2>/dev/null || true
        _hsc_rc=124
        _hsc_outer_timeout=1
    else
        wait "$_hsc_pid" 2>/dev/null
        _hsc_rc=$?
        _hsc_outer_timeout=0
        if [ -r "$_hsc_out_tmp" ]; then
            IFS= read -r _hsc_line < "$_hsc_out_tmp" || _hsc_line=""
        fi
    fi
    rm -f "$_hsc_out_tmp" 2>/dev/null || true

    _hsc_verdict=""
    _hsc_detail=""
    _hsc_stage=""
    _hsc_reason=""
    _hsc_duration=""
    for _hsc_tok in $_hsc_line; do
        case "$_hsc_tok" in
            verdict=*) _hsc_verdict=${_hsc_tok#verdict=} ;;
            detail=*) _hsc_detail=${_hsc_tok#detail=} ;;
            stage=*) _hsc_stage=${_hsc_tok#stage=} ;;
            reason=*) _hsc_reason=${_hsc_tok#reason=} ;;
            duration_ms=*) _hsc_duration=${_hsc_tok#duration_ms=} ;;
            *) ;;
        esac
    done
    _hsc_detail="$(health_probe_sanitize_detail "$_hsc_detail")"
    _hsc_stage="$(health_probe_sanitize_detail "$_hsc_stage")"
    _hsc_reason="$(health_probe_sanitize_detail "$_hsc_reason")"
    case "$_hsc_duration" in ''|*[!0-9]*) _hsc_duration="" ;; esac

    if [ "$_hsc_outer_timeout" = 1 ]; then
        HEALTH_SOCKS_VERDICT="inconclusive"
        HEALTH_SOCKS_DETAIL="socks5-timeout"
        HEALTH_SOCKS_STAGE="timeout"
        HEALTH_SOCKS_REASON="deadline-exceeded"
        return 1
    fi
    if [ "$_hsc_rc" -eq 0 ] && [ "$_hsc_verdict" = "ok" ] && \
       { [ "$_hsc_detail" = "socks5-method-noauth" ] || [ -z "$_hsc_detail" ]; }; then
        HEALTH_SOCKS_VERDICT="ok"
        HEALTH_SOCKS_DETAIL=${_hsc_detail:-socks5-method-noauth}
        HEALTH_SOCKS_STAGE=${_hsc_stage:-validate}
        HEALTH_SOCKS_REASON=${_hsc_reason:-no-auth}
        HEALTH_SOCKS_DURATION_MS=$_hsc_duration
        return 0
    fi

    HEALTH_SOCKS_VERDICT=${_hsc_verdict:-failed}
    HEALTH_SOCKS_STAGE=${_hsc_stage:-helper}
    HEALTH_SOCKS_REASON=${_hsc_reason:-helper-error}
    HEALTH_SOCKS_DURATION_MS=$_hsc_duration
    if [ -n "$_hsc_detail" ]; then
        HEALTH_SOCKS_DETAIL=$_hsc_detail
    elif [ "$_hsc_rc" -eq 0 ]; then
        HEALTH_SOCKS_DETAIL="socks5-invalid-helper-output"
        HEALTH_SOCKS_STAGE="helper"
        HEALTH_SOCKS_REASON="invalid-output"
    else
        HEALTH_SOCKS_DETAIL="socks5-helper-rc-${_hsc_rc}"
    fi
    return 1
}
# <<< psiphon-health <<<

cmd_matches_any_project() {
    _cmap_pid=$1
    case "$_cmap_pid" in ''|*[!0-9]*) return 1 ;; esac
    if [ -r "/proc/$_cmap_pid/cmdline" ]; then
        tr '\0' '\n' < "/proc/$_cmap_pid/cmdline" 2>/dev/null | awk -v p="$PREFIX" -v rp="$REAL_PREFIX" '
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
            if [ "${PSIPHON_LOCK_TAKEOVER:-0}" = "1" ]; then
                # CLI update execs the installer in-place: adopt ownership so
                # the surviving process releases the lock on exit/SIGTERM.
                OPS_LOCK_TOKEN="$PSIPHON_LOCK_HELD"
                OPS_LOCK_OWNED=1
                unset PSIPHON_LOCK_TAKEOVER 2>/dev/null || true
            fi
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

write_current() {
    _wc_ver=$1
    mkdir -p "$LIB_DIR" 2>/dev/null || return 1
    _wc_tmp="$CURRENT_FILE.tmp.$$"
    if ! printf '%s\n' "$_wc_ver" > "$_wc_tmp" 2>/dev/null; then
        rm -f "$_wc_tmp"
        return 1
    fi
    if ! chmod 644 "$_wc_tmp" 2>/dev/null; then
        rm -f "$_wc_tmp"
        return 1
    fi
    if ! mv -f "$_wc_tmp" "$CURRENT_FILE" 2>/dev/null; then
        rm -f "$_wc_tmp"
        return 1
    fi
    sync 2>/dev/null || true
    return 0
}

link_one() {
    _lo_dest=$1
    _lo_target=$2
    _lo_dir="${_lo_dest%/*}"
    [ "$_lo_dir" = "$_lo_dest" ] && _lo_dir="."
    mkdir -p "$_lo_dir" 2>/dev/null || return 1
    _lo_tmp="$_lo_dest.tmp.$$"
    rm -f "$_lo_tmp" 2>/dev/null || true
    if ! ln -s "$_lo_target" "$_lo_tmp" 2>/dev/null; then
        rm -f "$_lo_tmp"
        return 1
    fi
    if ! mv -f "$_lo_tmp" "$_lo_dest" 2>/dev/null; then
        rm -f "$_lo_tmp"
        return 1
    fi
    return 0
}

link_links_for() {
    _ll_ver=$1
    _ll_base="$LIB_DIR/$_ll_ver"
    link_one "$BIN_DIR/psiphon" "$_ll_base/bin/psiphon" || return 1
    link_one "$SBIN_DIR/psiphon-run" "$_ll_base/sbin/psiphon-run" || return 1
    link_one "$SBIN_DIR/psiphon-supervisor" "$_ll_base/sbin/psiphon-supervisor" || return 1
    link_one "$SBIN_DIR/psiphon-watchdog" "$_ll_base/sbin/psiphon-watchdog" || return 1
    link_one "$SBIN_DIR/psiphon-watchdogd" "$_ll_base/sbin/psiphon-watchdogd" || return 1
    for _ll_opt in psiphon-check-youtube psiphon-check-gemini psiphon-check-custom psiphon-ndm; do
        if [ -f "$_ll_base/sbin/$_ll_opt" ]; then
            link_one "$SBIN_DIR/$_ll_opt" "$_ll_base/sbin/$_ll_opt" || return 1
        elif [ -L "$SBIN_DIR/$_ll_opt" ]; then
            _ll_old="$(readlink "$SBIN_DIR/$_ll_opt" 2>/dev/null || true)"
            case "$_ll_old" in
                "$LIB_DIR"/*/sbin/"$_ll_opt")
                    rm -f "$SBIN_DIR/$_ll_opt" || return 1
                    ;;
                *)
                    return 1
                    ;;
            esac
        fi
    done
    if [ -f "$_ll_base/sbin/psiphon-probe" ]; then
        link_one "$SBIN_DIR/psiphon-probe" "$_ll_base/sbin/psiphon-probe" || return 1
    elif [ -L "$SBIN_DIR/psiphon-probe" ]; then
        _ll_old="$(readlink "$SBIN_DIR/psiphon-probe" 2>/dev/null || true)"
        case "$_ll_old" in
            "$LIB_DIR"/*/sbin/psiphon-probe)
                rm -f "$SBIN_DIR/psiphon-probe" || return 1
                ;;
            *)
                return 1
                ;;
        esac
    fi
    link_one "$SBIN_DIR/psiphon-tunnel-core" "$_ll_base/sbin/psiphon-tunnel-core" || return 1
    link_one "$INIT_DEST" "$_ll_base/etc/init.d/S99psiphon" || return 1
    link_one "$TEMPLATE_LINK" "$_ll_base/etc/psiphon/psiphon.config.in" || return 1
    return 0
}

valid_installed_version_dir() {
    _vvd_ver=$1
    case "$_vvd_ver" in ''|*[!0-9A-Za-z._-]*) return 1 ;; esac
    _vvd_base="$LIB_DIR/$_vvd_ver"
    [ -d "$_vvd_base" ] && [ ! -L "$_vvd_base" ] || return 1
    for _vvd_rel in \
        bin/psiphon \
        sbin/psiphon-run \
        sbin/psiphon-supervisor \
        sbin/psiphon-watchdog \
        sbin/psiphon-watchdogd \
        sbin/psiphon-tunnel-core \
        etc/init.d/S99psiphon
    do
        [ -f "$_vvd_base/$_vvd_rel" ] && [ -x "$_vvd_base/$_vvd_rel" ] || return 1
    done
    [ -s "$_vvd_base/manifest" ] && [ -s "$_vvd_base/etc/psiphon/psiphon.config.in" ] || return 1
    _vvd_pkg="$(sed -n 's/^PACKAGE_VERSION=//p' "$_vvd_base/manifest" 2>/dev/null | head -n 1 | tr -d '\r')"
    [ -z "$_vvd_pkg" ] || [ "$_vvd_pkg" = "$_vvd_ver" ] || return 1
    return 0
}

read_current_version_only() {
    OLD_VER=""
    [ -f "$CURRENT_FILE" ] || return 1
    IFS= read -r _rcv < "$CURRENT_FILE" || [ -n "$_rcv" ] || return 1
    _rcv="${_rcv%"$CR"}"
    valid_version "$_rcv" || return 1
    OLD_VER="$_rcv"
    return 0
}

save_settings_snapshot() {
    [ -f "$SETTINGS" ] || return 1
    mkdir -p "$LIB_DIR" 2>/dev/null || return 1
    _sss_tmp="$SETTINGS_SNAPSHOT_FILE.tmp.$$"
    rm -f "$_sss_tmp" 2>/dev/null || true
    if ! (umask 077; cp "$SETTINGS" "$_sss_tmp") 2>/dev/null; then
        rm -f "$_sss_tmp" 2>/dev/null || true
        return 1
    fi
    if ! chmod 600 "$_sss_tmp" 2>/dev/null; then
        rm -f "$_sss_tmp" 2>/dev/null || true
        return 1
    fi
    if ! mv -f "$_sss_tmp" "$SETTINGS_SNAPSHOT_FILE" 2>/dev/null; then
        rm -f "$_sss_tmp" 2>/dev/null || true
        return 1
    fi
    sync 2>/dev/null || true
    return 0
}

restore_settings_snapshot() {
    [ -f "$SETTINGS_SNAPSHOT_FILE" ] || return 1
    mkdir -p "$SETTINGS_DIR" 2>/dev/null || return 1
    _rss_tmp="$SETTINGS.tmp.$$"
    rm -f "$_rss_tmp" 2>/dev/null || true
    if ! (umask 077; cp "$SETTINGS_SNAPSHOT_FILE" "$_rss_tmp") 2>/dev/null; then
        rm -f "$_rss_tmp" 2>/dev/null || true
        return 1
    fi
    if ! chmod 600 "$_rss_tmp" 2>/dev/null; then
        rm -f "$_rss_tmp" 2>/dev/null || true
        return 1
    fi
    if ! mv -f "$_rss_tmp" "$SETTINGS" 2>/dev/null; then
        rm -f "$_rss_tmp" 2>/dev/null || true
        return 1
    fi
    sync 2>/dev/null || true
    return 0
}

remove_settings_snapshot() {
    rm -f "$SETTINGS_SNAPSHOT_FILE" "$SETTINGS_SNAPSHOT_FILE.tmp.$$" 2>/dev/null || true
}

TXN_RUNNING_INSTANCES=""

valid_instance_list_txn() {
    _vilt_raw=${1:-}
    [ -n "$_vilt_raw" ] || return 0
    case "$_vilt_raw" in
        *[!a-z0-9_\ -]*) return 1 ;;
    esac
    for _vilt_tok in $_vilt_raw; do
        case "$_vilt_tok" in
            ''|default|all|current|tmp|instances|-*|_*|.*) return 1 ;;
        esac
        [ "${#_vilt_tok}" -le 24 ] || return 1
    done
    return 0
}

write_transaction() {
    mkdir -p "$LIB_DIR" 2>/dev/null || return 1
    _wt_tmp="$TRANSACTION_FILE.tmp.$$"
    {
        printf 'version=2\n'
        printf 'op=%s\n' "$TXN_OP"
        printf 'phase=%s\n' "$TXN_PHASE"
        printf 'from=%s\n' "$TXN_FROM"
        printf 'to=%s\n' "$TXN_TO"
        printf 'backup=%s\n' "$TXN_BACKUP"
        printf 'was_running=%s\n' "$TXN_WAS_RUNNING"
        printf 'running_instances=%s\n' "$TXN_RUNNING_INSTANCES"
        printf 'fresh=%s\n' "$TXN_FRESH"
        printf 'settings_existed=%s\n' "$TXN_SETTINGS_EXISTED"
        printf 'data_existed=%s\n' "$TXN_DATA_EXISTED"
        printf 'settings_snapshot=%s\n' "$TXN_SETTINGS_SNAPSHOT"
    } > "$_wt_tmp" 2>/dev/null || {
        rm -f "$_wt_tmp"
        return 1
    }
    chmod 600 "$_wt_tmp" 2>/dev/null || true
    if ! mv -f "$_wt_tmp" "$TRANSACTION_FILE" 2>/dev/null; then
        rm -f "$_wt_tmp"
        return 1
    fi
    sync 2>/dev/null || true
    return 0
}

read_transaction() {
    TXN_OP=""
    TXN_PHASE=""
    TXN_FROM=""
    TXN_TO=""
    TXN_BACKUP=""
    TXN_WAS_RUNNING="0"
    TXN_RUNNING_INSTANCES=""
    TXN_FRESH="0"
    TXN_SETTINGS_EXISTED="1"
    TXN_DATA_EXISTED="1"
    TXN_SETTINGS_SNAPSHOT="0"
    [ -r "$TRANSACTION_FILE" ] || return 1
    _rt_line=""
    while IFS= read -r _rt_line || [ -n "$_rt_line" ]; do
        _rt_line="${_rt_line%"$CR"}"
        case "$_rt_line" in
            ''|'#'*) continue ;;
            *=*) ;;
            *) continue ;;
        esac
        _rt_key=${_rt_line%%=*}
        _rt_val=${_rt_line#*=}
        case "$_rt_key" in
            op) TXN_OP=$_rt_val ;;
            phase) TXN_PHASE=$_rt_val ;;
            from) TXN_FROM=$_rt_val ;;
            to) TXN_TO=$_rt_val ;;
            backup) TXN_BACKUP=$_rt_val ;;
            was_running) TXN_WAS_RUNNING=$_rt_val ;;
            running_instances) TXN_RUNNING_INSTANCES=$_rt_val ;;
            fresh) TXN_FRESH=$_rt_val ;;
            settings_existed) TXN_SETTINGS_EXISTED=$_rt_val ;;
            data_existed) TXN_DATA_EXISTED=$_rt_val ;;
            settings_snapshot) TXN_SETTINGS_SNAPSHOT=$_rt_val ;;
            *) ;;
        esac
    done < "$TRANSACTION_FILE"
    return 0
}

ensure_work_dir() {
    if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
        return 0
    fi
    mkdir -p "$TMPBASE" 2>/dev/null || return 1
    WORK_DIR="$(umask 077; mktemp -d "$TMPBASE/psiphon-install.XXXXXX" 2>/dev/null)" || {
        WORK_DIR=""
        return 1
    }
    chmod 700 "$WORK_DIR" 2>/dev/null || true
    return 0
}

fetch_url_to_file() {
    _fut_url=$1
    _fut_dest=$2
    curl -q -fsSL --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --max-time 300 \
        --retry 3 --retry-delay 2 --retry-connrefused \
        -o "$_fut_dest" -- "$_fut_url" < /dev/null &
    CURL_PID=$!
    wait "$CURL_PID"
    _fut_rc=$?
    CURL_PID=""
    if [ "$_fut_rc" -ne 0 ]; then
        return 1
    fi
    if [ ! -s "$_fut_dest" ]; then
        return 1
    fi
    return 0
}

ensure_stage_dir() {
    if [ ! -d "$LIB_DIR" ]; then
        mkdir -p "$LIB_DIR" 2>/dev/null || return 1
        RUN_CREATED_LIB=1
    fi
    STAGE_DIR="$(umask 077; mktemp -d "$LIB_DIR/.staging.XXXXXX" 2>/dev/null)" || {
        STAGE_DIR=""
        return 1
    }
    chmod 700 "$STAGE_DIR" 2>/dev/null || true
    return 0
}

valid_backup_name() {
    case "${1:-}" in
        ''|*/*|.|..) return 1 ;;
        .old.*|.backup.*) return 0 ;;
    esac
    return 1
}

stop_tracked_pid_minimal() {
    _stp_file=$1
    _stp_name1=$2
    _stp_name2=${3:-}
    pid_record_read "$_stp_file" || {
        rm -f "$_stp_file" "$_stp_file.start" 2>/dev/null || true
        return 0
    }
    _stp_pid=$REC_PID
    _stp_match=0
    if cmd_matches_name "$_stp_pid" "$_stp_name1"; then
        _stp_match=1
    fi
    if [ -n "$_stp_name2" ] && cmd_matches_name "$_stp_pid" "$_stp_name2"; then
        _stp_match=1
    fi
    if [ "$_stp_match" = 1 ]; then
        kill -TERM "$_stp_pid" 2>/dev/null || true
        _stp_i=0
        while pid_alive "$_stp_pid" && [ "$_stp_i" -lt 5 ]; do
            sleep 1 &
            wait $! 2>/dev/null || true
            _stp_i=$((_stp_i + 1))
        done
        if pid_alive "$_stp_pid"; then
            kill -KILL "$_stp_pid" 2>/dev/null || true
        fi
    fi
    rm -f "$_stp_file" "$_stp_file.start" 2>/dev/null || true
    return 0
}

stop_service_minimal() {
    if [ -x "$INIT_DEST" ]; then
        (unset PSIPHON_INSTANCE; "$INIT_DEST" stop </dev/null >/dev/null 2>&1) || true
    fi
    stop_tracked_pid_minimal "$SUP_PID_FILE" "psiphon-supervisor" ""
    stop_tracked_pid_minimal "$CLIENT_PID_FILE" "psiphon-tunnel-core" "psiphon-run"
    rm -f "$RUN_DIR/rotate.request" 2>/dev/null || true
    return 0
}

start_service_minimal() {
    [ -x "$INIT_DEST" ] || return 1
    if ! PSIPHON_INSTANCE=default PSIPHON_MANUAL_START=1 "$INIT_DEST" start </dev/null >/dev/null 2>&1; then
        return 1
    fi
    _ssm_i=0
    while [ "$_ssm_i" -lt 8 ]; do
        if pid_record_read "$SUP_PID_FILE" && \
           cmd_matches_name "$REC_PID" "psiphon-supervisor"; then
            return 0
        fi
        sleep 1 &
        wait $! 2>/dev/null || true
        _ssm_i=$((_ssm_i + 1))
    done
    return 1
}

cleanup_stale_state() {
    for _css_path in "$TMPBASE"/psiphon-install.* "$TMPBASE"/psiphon-update.*; do
        if [ -n "${PSIPHON_UPDATE_TMP_DIR:-}" ] && [ "$_css_path" = "$PSIPHON_UPDATE_TMP_DIR" ]; then
            continue
        fi
        if [ -n "${WORK_DIR:-}" ] && [ "$_css_path" = "$WORK_DIR" ]; then
            continue
        fi
        if [ -e "$_css_path" ] || [ -L "$_css_path" ]; then
            rm -rf "$_css_path" 2>/dev/null || true
        fi
    done
    if [ -d "$LIB_DIR" ]; then
        for _css_path in "$LIB_DIR"/.staging.*; do
            if [ -e "$_css_path" ] || [ -L "$_css_path" ]; then
                rm -rf "$_css_path" 2>/dev/null || true
            fi
        done
        if [ ! -f "$TRANSACTION_FILE" ]; then
            for _css_path in "$LIB_DIR"/.old.* "$LIB_DIR"/.backup.* \
                "$SETTINGS_SNAPSHOT_FILE" "$LIB_DIR"/.settings.prev.tmp.*; do
                if [ -e "$_css_path" ] || [ -L "$_css_path" ]; then
                    rm -rf "$_css_path" 2>/dev/null || true
                fi
            done
        fi
    fi
    return 0
}

remove_transaction_file() {
    rm -f "$TRANSACTION_FILE" 2>/dev/null || return 1
    if [ -e "$TRANSACTION_FILE" ] || [ -L "$TRANSACTION_FILE" ]; then
        return 1
    fi
    return 0
}

cleanup_finished_recovery_artifacts() {
    remove_settings_snapshot
    if [ -d "$LIB_DIR" ]; then
        for _cfra_path in "$LIB_DIR"/.settings.prev.tmp.* "$LIB_DIR"/.old.* "$LIB_DIR"/.backup.*; do
            if [ -e "$_cfra_path" ] || [ -L "$_cfra_path" ]; then
                rm -rf "$_cfra_path" 2>/dev/null || true
            fi
        done
    fi
    return 0
}

restore_backup_for_target() {
    _rbt_to=$1
    _rbt_backup=$2
    [ -n "$_rbt_to" ] || return 1
    valid_version "$_rbt_to" || return 1
    valid_backup_name "$_rbt_backup" || return 1
    _rbt_target="$LIB_DIR/$_rbt_to"
    _rbt_source="$LIB_DIR/$_rbt_backup"
    [ -d "$_rbt_source" ] || return 1
    [ ! -L "$_rbt_source" ] || return 1
    if [ -e "$_rbt_target" ] || [ -L "$_rbt_target" ]; then
        rm -rf "${LIB_DIR:?}/${_rbt_to:?}" 2>/dev/null || return 1
        if [ -e "$_rbt_target" ] || [ -L "$_rbt_target" ]; then
            return 1
        fi
    fi
    if [ -e "$_rbt_target" ] || [ -L "$_rbt_target" ]; then
        return 1
    fi
    if ! mv "$_rbt_source" "$_rbt_target" 2>/dev/null; then
        return 1
    fi
    if [ -e "$_rbt_source" ] || [ -L "$_rbt_source" ]; then
        return 1
    fi
    if [ ! -d "$_rbt_target" ] || [ -L "$_rbt_target" ]; then
        return 1
    fi
    # A nested mv (target existed as a directory) would place the backup at
    # target/<backup-basename>; reject and restore its original path.
    if [ -e "$_rbt_target/${_rbt_backup##*/}" ] || [ -L "$_rbt_target/${_rbt_backup##*/}" ]; then
        mv "$_rbt_target/${_rbt_backup##*/}" "$_rbt_source" 2>/dev/null || true
        return 1
    fi
    return 0
}

own_client_owns_inode() {
    _ocoi_pid=$1
    _ocoi_inode=$2
    [ -n "$_ocoi_pid" ] && [ -n "$_ocoi_inode" ] && [ "$_ocoi_inode" != "0" ] || return 1
    [ -d "/proc/$_ocoi_pid/fd" ] && [ -r "/proc/$_ocoi_pid/fd" ] || return 2
    for _ocoi_fd in "/proc/$_ocoi_pid/fd"/*; do
        [ -L "$_ocoi_fd" ] || continue
        if [ "$(readlink "$_ocoi_fd" 2>/dev/null || true)" = "socket:[$_ocoi_inode]" ]; then
            return 0
        fi
    done
    return 1
}

# --- Service verification and rollback helpers ------------------------------

SV_CLI_PID=""
SV_CLI_ID=""
SV_GEN=""

check_loopback_listener_owned() {
    _cllo_port=$1
    _cllo_pid=$2
    CL_DIAG="unknown"
    CL_INODE=""
    _cllo_hex="$(printf '%04X' "$_cllo_port" 2>/dev/null)" || {
        CL_DIAG="invalid-port"
        return 1
    }
    _cllo_inos=""
    _cllo_wild=0
    _cllo_table_read=0
    if [ -r "$NET_TCP_FILE" ]; then
        if _cllo_r4="$(awk -v p="$_cllo_hex" '
            NR > 1 {
                split($2, a, ":")
                if (toupper(a[2]) == p && toupper($4) == "0A") {
                    addr = toupper(a[1])
                    ino = ($10 ~ /^[0-9]+$/) ? $10 : "0"
                    if (addr == "00000000") print "W"
                    else if (addr == "0100007F" || addr == "7F000001") print ino
                }
            }
        ' "$NET_TCP_FILE" 2>/dev/null)"; then
            _cllo_table_read=1
            for _cllo_tok in $_cllo_r4; do
                if [ "$_cllo_tok" = "W" ]; then
                    _cllo_wild=1
                else
                    _cllo_inos="$_cllo_inos $_cllo_tok"
                fi
            done
        fi
    fi
    if [ -r "$NET_TCP6_FILE" ]; then
        if _cllo_r6="$(awk -v p="$_cllo_hex" '
            NR > 1 {
                split($2, a, ":")
                if (toupper(a[2]) == p && toupper($4) == "0A") {
                    addr = toupper(a[1])
                    ino = ($10 ~ /^[0-9]+$/) ? $10 : "0"
                    if (addr == "00000000000000000000000000000000" ||
                        addr == "0000000000000000FFFF000000000000" ||
                        addr == "00000000000000000000FFFF00000000") print "W"
                    else if (addr == "0000000000000000FFFF00000100007F" ||
                             addr == "00000000000000000000FFFF7F000001" ||
                             addr == "00000000000000000000000001000000" ||
                             addr == "00000000000000000000000000000001") print ino
                }
            }
        ' "$NET_TCP6_FILE" 2>/dev/null)"; then
            _cllo_table_read=1
            for _cllo_tok in $_cllo_r6; do
                if [ "$_cllo_tok" = "W" ]; then
                    _cllo_wild=1
                else
                    _cllo_inos="$_cllo_inos $_cllo_tok"
                fi
            done
        fi
    fi
    if [ "$_cllo_wild" = 1 ]; then
        CL_DIAG="wildcard-binding"
        return 1
    fi
    if [ "$_cllo_table_read" != 1 ]; then
        if [ -d /proc ] || [ -n "${PSIPHON_NET_TCP_FILE:-}" ]; then
            CL_DIAG="proc-net-unavailable"
            return 1
        fi
        CL_DIAG="ok-no-proc"
        return 0
    fi
    if [ -z "$_cllo_inos" ]; then
        CL_DIAG="not-listening"
        return 1
    fi
    for _cllo_ino in $_cllo_inos; do
        _cllo_rc=0
        own_client_owns_inode "$_cllo_pid" "$_cllo_ino" || _cllo_rc=$?
        if [ "$_cllo_rc" = 0 ] || [ "$_cllo_rc" = 2 ]; then
            CL_INODE="$_cllo_ino"
            CL_DIAG="ok"
            return 0
        fi
    done
    CL_INODE=${_cllo_inos# }
    CL_INODE=${CL_INODE%% *}
    CL_DIAG="foreign-owner"
    return 1
}

# select the helper binary for readiness checks. Missing/incompatible helper
# fails closed; it is never treated as a successful health check.
readiness_probe_select() {
    READINESS_PROBE_BIN=""
    READINESS_PROBE_ERROR=""
    if [ -n "${PSIPHON_PROBE_BIN:-}" ]; then
        if health_probe_find "$PSIPHON_PROBE_BIN"; then
            READINESS_PROBE_BIN=$HEALTH_PROBE_BIN
            return 0
        fi
        READINESS_PROBE_ERROR=$HEALTH_PROBE_ERROR
        return 1
    fi
    if [ -n "${READINESS_PROBE_PREFER:-}" ] && health_probe_supports_socks5 "$READINESS_PROBE_PREFER"; then
        READINESS_PROBE_BIN=$READINESS_PROBE_PREFER
        return 0
    fi
    if [ -n "${STAGED_PROBE_BIN:-}" ]; then
        if health_probe_find "$STAGED_PROBE_BIN"; then
            READINESS_PROBE_BIN="$STAGED_PROBE_BIN"
            return 0
        fi
        READINESS_PROBE_ERROR=$HEALTH_PROBE_ERROR
        return 1
    fi
    set -- "$SBIN_DIR/psiphon-probe"
    if [ -r "$CURRENT_FILE" ]; then
        _rps_ver=""
        IFS= read -r _rps_ver < "$CURRENT_FILE" || _rps_ver=""
        _rps_ver=${_rps_ver%"$CR"}
        case "$_rps_ver" in
            ''|*[!0-9A-Za-z._-]*) ;;
            *) set -- "$@" "$LIB_DIR/$_rps_ver/sbin/psiphon-probe" ;;
        esac
    fi
    for _rps_dir in "$LIB_DIR"/*; do
        [ -d "$_rps_dir" ] || continue
        _rps_ver=${_rps_dir##*/}
        case "$_rps_ver" in .*) continue ;; esac
        set -- "$@" "$_rps_dir/sbin/psiphon-probe"
    done
    if health_probe_find "$@"; then
        READINESS_PROBE_BIN=$HEALTH_PROBE_BIN
        return 0
    fi
    READINESS_PROBE_ERROR=$HEALTH_PROBE_ERROR
    return 1
}

# snapshot a compatible helper before a recovery deletes a target version dir.
readiness_probe_snapshot() {
    readiness_probe_select || return 1
    _rpsn_src=$READINESS_PROBE_BIN
    if [ -z "$_rpsn_src" ] || [ ! -f "$_rpsn_src" ]; then
        return 1
    fi
    ensure_work_dir || return 1
    _rpsn_dst="$WORK_DIR/psiphon-probe.recovery"
    if [ "$_rpsn_src" = "$_rpsn_dst" ]; then
        STAGED_PROBE_BIN=$_rpsn_dst
        return 0
    fi
    if ! cp "$_rpsn_src" "$_rpsn_dst" 2>/dev/null; then
        return 1
    fi
    chmod 700 "$_rpsn_dst" 2>/dev/null || return 1
    if ! health_probe_supports_socks5 "$_rpsn_dst"; then
        rm -f "$_rpsn_dst" 2>/dev/null || true
        return 1
    fi
    STAGED_PROBE_BIN=$_rpsn_dst
    READINESS_PROBE_BIN=$_rpsn_dst
    return 0
}

read_instance_ports() {
    _rip_file=$1
    RIP_SOCKS="10810"
    RIP_HTTP_ENABLED="0"
    RIP_HTTP_PORT="8080"
    [ -r "$_rip_file" ] || return 0
    _rip_line=""
    while IFS= read -r _rip_line || [ -n "$_rip_line" ]; do
        _rip_line="${_rip_line%"$CR"}"
        case "$_rip_line" in
            ''|'#'*) continue ;;
            *=*) ;;
            *) continue ;;
        esac
        _rip_k="${_rip_line%%=*}"
        _rip_v="${_rip_line#*=}"
        case "$_rip_v" in
            \"*\") _rip_v="${_rip_v#\"}"; _rip_v="${_rip_v%\"}" ;;
            \'*\') _rip_v="${_rip_v#\'}"; _rip_v="${_rip_v%\'}" ;;
        esac
        case "$_rip_k" in
            SOCKS_PORT) valid_port "$_rip_v" && RIP_SOCKS="$_rip_v" ;;
            HTTP_ENABLED) [ "$_rip_v" = "1" ] && RIP_HTTP_ENABLED="1" || RIP_HTTP_ENABLED="0" ;;
            HTTP_PORT) valid_port "$_rip_v" && RIP_HTTP_PORT="$_rip_v" ;;
        esac
    done < "$_rip_file"
    return 0
}

# Structured readiness diagnostics (safe fields only: PIDs, state, generation,
# local port, socket inode, helper capability/error; no secrets or payloads).
SV_SUP_PID=""
SV_CLI_PID=""
SV_CLI_ID=""
SV_STATE=""
SV_GEN=""
SV_PORT=""
SV_SOCK_INODE=""
SV_DIAG_STAGE=""
SV_DIAG_DETAIL=""
SV_PID_CHANGED=""
SV_IDENTITY_CHANGED=""
SV_GENERATION_CHANGED=""
SV_GENERATION_RESET=""
SV_LAST_SUP_PID=""
SV_LAST_CLI_PID=""
SV_LAST_CLI_ID=""
SV_LAST_GEN=""

service_viable_for_instance() {
    _svi_inst=$1
    _svi_socks=$2
    _svi_http_en=${3:-0}
    _svi_http_port=${4:-}
    SV_CLI_PID=""
    SV_CLI_ID=""
    SV_GEN=""
    SV_DIAG_STAGE=""
    SV_DIAG_DETAIL=""
    SV_SUP_PID=""
    SV_CLI_PID=""
    SV_STATE=""
    SV_GEN=""
    SV_PORT="$_svi_socks"
    SV_SOCK_INODE=""
    if [ "$_svi_inst" = "default" ]; then
        _svi_run="$RUN_DIR"
    else
        _svi_run="$TMPBASE/psiphon/instances/$_svi_inst/run"
    fi
    if [ ! -e "$_svi_run/supervisor.pid" ]; then
        SV_DIAG_STAGE="supervisor"
        SV_DIAG_DETAIL="pid-file-missing"
        return 1
    fi
    if ! pid_record_read "$_svi_run/supervisor.pid"; then
        SV_DIAG_STAGE="supervisor"
        SV_DIAG_DETAIL="pid-dead-or-mismatch"
        return 1
    fi
    _sv_sup=$REC_PID
    SV_SUP_PID=$_sv_sup
    if ! cmd_matches_name "$_sv_sup" "psiphon-supervisor"; then
        SV_DIAG_STAGE="supervisor"
        SV_DIAG_DETAIL="cmd-mismatch"
        return 1
    fi
    if [ ! -r "$_svi_run/supervisor.state" ]; then
        SV_DIAG_STAGE="state"
        SV_DIAG_DETAIL="file-missing"
        return 1
    fi
    _sv_state="$(sed -n 's/^state=//p' "$_svi_run/supervisor.state" 2>/dev/null | head -n 1 | tr -d '\r')"
    SV_STATE=${_sv_state:-unknown}
    if [ "$_sv_state" != "running" ]; then
        SV_DIAG_STAGE="state"
        SV_DIAG_DETAIL="state-${_sv_state:-unknown}"
        if [ "$_sv_state" = "backoff" ] || [ "$_sv_state" = "error" ] || [ "$_sv_state" = "stopped" ]; then
            return 1
        fi
        # Initial "starting" state can precede client publication; keep the
        # detailed state but allow the caller to wait for the window.
        return 1
    fi
    _sv_last_exit="$(sed -n 's/^last_exit=//p' "$_svi_run/supervisor.state" 2>/dev/null | head -n 1 | tr -d '\r')"
    if [ -n "$_sv_last_exit" ]; then
        SV_DIAG_STAGE="state"
        SV_DIAG_DETAIL="last-exit-${_sv_last_exit}"
        return 1
    fi
    if [ ! -e "$_svi_run/client.pid" ]; then
        SV_DIAG_STAGE="client"
        SV_DIAG_DETAIL="pid-file-missing"
        return 1
    fi
    if ! pid_record_read "$_svi_run/client.pid"; then
        SV_DIAG_STAGE="client"
        SV_DIAG_DETAIL="pid-dead-or-mismatch"
        return 1
    fi
    _sv_cli=$REC_PID
    SV_CLI_PID=$_sv_cli
    if ! cmd_matches_name "$_sv_cli" "psiphon-tunnel-core"; then
        SV_DIAG_STAGE="client"
        SV_DIAG_DETAIL="cmd-mismatch"
        return 1
    fi
    _sv_id="$(proc_identity "$_sv_cli" 2>/dev/null || true)"
    if [ -z "$_sv_id" ]; then
        SV_DIAG_STAGE="identity"
        SV_DIAG_DETAIL="unavailable"
        return 1
    fi
    _sv_gen=""
    if [ -r "$_svi_run/generation" ]; then
        _sv_gen="$(tr -d ' \t\r\n' < "$_svi_run/generation" 2>/dev/null || true)"
    fi
    SV_GEN=$_sv_gen
    if [ -z "$_sv_gen" ]; then
        SV_DIAG_STAGE="generation"
        SV_DIAG_DETAIL="missing"
        return 1
    fi
    if ! check_loopback_listener_owned "$_svi_socks" "$_sv_cli"; then
        SV_DIAG_STAGE="listener"
        SV_DIAG_DETAIL=${CL_DIAG:-not-listening}
        SV_SOCK_INODE=$CL_INODE
        return 1
    fi
    SV_SOCK_INODE=$CL_INODE
    if [ "$_svi_http_en" = "1" ] && valid_port "$_svi_http_port"; then
        if ! check_loopback_listener_owned "$_svi_http_port" "$_sv_cli"; then
            SV_DIAG_STAGE="http-listener"
            SV_DIAG_DETAIL=${CL_DIAG:-not-listening}
            SV_SOCK_INODE=$CL_INODE
            return 1
        fi
        SV_SOCK_INODE=$CL_INODE
    fi
    SV_CLI_PID="$_sv_cli"
    SV_CLI_ID="$_sv_id"
    SV_GEN="$_sv_gen"
    return 0
}

readiness_timeout_sec() {
    _rts_val=${PSIPHON_READINESS_TIMEOUT_SEC:-30}
    case "$_rts_val" in ''|*[!0-9]*|0*) _rts_val=30 ;; esac
    [ "$_rts_val" -ge 5 ] 2>/dev/null || _rts_val=5
    [ "$_rts_val" -le 300 ] 2>/dev/null || _rts_val=300
    printf '%s' "$_rts_val"
}

readiness_report_failure() {
    _rrf_inst=$1
    _rrf_elapsed=${2:-0}
    _rrf_samples=${3:-0}
    printf 'install.sh: readiness check failed: instance=%s stage=%s detail=%s elapsed=%ss samples=%s supervisor_pid=%s client_pid=%s state=%s identity=%s generation=%s port=%s socket_inode=%s helper=%s helper_error=%s\n' \
        "$_rrf_inst" "${READY_STAGE:-unknown}" "${READY_DETAIL:-unknown}" "$_rrf_elapsed" "$_rrf_samples" \
        "${SV_SUP_PID:-none}" "${SV_CLI_PID:-none}" "${SV_STATE:-unknown}" \
        "${SV_CLI_ID:-none}" "${SV_GEN:-none}" "${SV_PORT:-none}" \
        "${SV_SOCK_INODE:-none}" "${READINESS_PROBE_BIN:-none}" "${READINESS_PROBE_ERROR:-none}" >&2
    if [ -n "${SV_GENERATION_RESET:-}" ]; then
        printf 'install.sh: readiness detail: identity/generation churn during window (%s)\n' \
            "$SV_GENERATION_RESET" >&2
    fi
}

verify_service_instance() {
    _vsi_inst=${1:-default}
    if [ "$_vsi_inst" = "default" ]; then
        read_instance_ports "$SETTINGS"
    else
        read_instance_ports "$PREFIX/etc/psiphon/instances/$_vsi_inst/settings.conf"
    fi
    READY_STAGE=""
    READY_DETAIL=""
    SV_PORT=$RIP_SOCKS
    if ! readiness_probe_select; then
        READY_STAGE="helper"
        READY_DETAIL=${READINESS_PROBE_ERROR:-helper-missing}
        readiness_report_failure "$_vsi_inst" 0 0
        return 1
    fi
    _vs_timeout="$(readiness_timeout_sec)"
    _vs_start="$(date +%s)"
    _vs_deadline=$((_vs_start + _vs_timeout))
    _vs_try=0
    _vs_ok=0
    _vs_pid=""
    _vs_id=""
    _vs_gen=""
    _vs_handshake_fails=0
    _vs_last_stage=""
    _vs_last_detail=""
    SV_LAST_SUP_PID=""
    SV_LAST_CLI_PID=""
    SV_LAST_CLI_ID=""
    SV_LAST_GEN=""
    SV_GENERATION_RESET=""
    while :; do
        _vs_now="$(date +%s)"
        [ "$_vs_now" -lt "$_vs_deadline" ] || break
        _vs_try=$((_vs_try + 1))
        if service_viable_for_instance "$_vsi_inst" "$RIP_SOCKS" "$RIP_HTTP_ENABLED" "$RIP_HTTP_PORT"; then
            if [ -n "$SV_LAST_SUP_PID" ] && [ "$SV_SUP_PID" != "$SV_LAST_SUP_PID" ]; then
                SV_GENERATION_RESET="${SV_GENERATION_RESET:+$SV_GENERATION_RESET,}supervisor-pid"
            fi
            if [ -n "$SV_LAST_CLI_PID" ] && [ "$SV_CLI_PID" != "$SV_LAST_CLI_PID" ]; then
                SV_GENERATION_RESET="${SV_GENERATION_RESET:+$SV_GENERATION_RESET,}client-pid"
            fi
            if [ -n "$SV_LAST_CLI_ID" ] && [ "$SV_CLI_ID" != "$SV_LAST_CLI_ID" ]; then
                SV_GENERATION_RESET="${SV_GENERATION_RESET:+$SV_GENERATION_RESET,}identity"
            fi
            if [ -n "$SV_LAST_GEN" ] && [ "$SV_GEN" != "$SV_LAST_GEN" ]; then
                SV_GENERATION_RESET="${SV_GENERATION_RESET:+$SV_GENERATION_RESET,}generation"
            fi
            SV_LAST_SUP_PID=$SV_SUP_PID
            SV_LAST_CLI_PID=$SV_CLI_PID
            SV_LAST_CLI_ID=$SV_CLI_ID
            SV_LAST_GEN=$SV_GEN
            if health_socks5_check "$READINESS_PROBE_BIN" "$RIP_SOCKS" 2; then
                if [ "$_vs_ok" -eq 0 ]; then
                    _vs_pid="$SV_CLI_PID"
                    _vs_id="$SV_CLI_ID"
                    _vs_gen="$SV_GEN"
                    _vs_ok=1
                elif [ "$SV_CLI_PID" = "$_vs_pid" ] && [ "$SV_CLI_ID" = "$_vs_id" ] && [ "$SV_GEN" = "$_vs_gen" ]; then
                    _vs_ok=$((_vs_ok + 1))
                else
                    _vs_pid="$SV_CLI_PID"
                    _vs_id="$SV_CLI_ID"
                    _vs_gen="$SV_GEN"
                    _vs_ok=1
                fi
                _vs_handshake_fails=0
                _vs_last_stage="socks5"
                _vs_last_detail="$HEALTH_SOCKS_DETAIL"
                if [ "$_vs_ok" -ge 3 ]; then
                    if service_viable_for_instance "$_vsi_inst" "$RIP_SOCKS" "$RIP_HTTP_ENABLED" "$RIP_HTTP_PORT" && \
                       [ "$SV_CLI_PID" = "$_vs_pid" ] && [ "$SV_CLI_ID" = "$_vs_id" ] && [ "$SV_GEN" = "$_vs_gen" ]; then
                        READY_STAGE="ready"
                        READY_DETAIL="socks5-method-noauth"
                        return 0
                    fi
                    _vs_ok=0
                fi
            else
                _vs_ok=0
                _vs_pid=""
                _vs_id=""
                _vs_gen=""
                _vs_handshake_fails=$((_vs_handshake_fails + 1))
                READY_STAGE="socks5"
                READY_DETAIL=${HEALTH_SOCKS_DETAIL:-socks5-failed}
                _vs_last_stage="socks5"
                _vs_last_detail=$READY_DETAIL
                if [ "$_vs_handshake_fails" -ge 3 ]; then
                    _vs_elapsed=$(( $(date +%s) - _vs_start ))
                    readiness_report_failure "$_vsi_inst" "$_vs_elapsed" "$_vs_try"
                    return 1
                fi
            fi
        else
            _vs_ok=0
            _vs_pid=""
            _vs_id=""
            _vs_gen=""
            _vs_last_stage=$SV_DIAG_STAGE
            _vs_last_detail=$SV_DIAG_DETAIL
            READY_STAGE=$SV_DIAG_STAGE
            READY_DETAIL=$SV_DIAG_DETAIL
            case "$SV_DIAG_STAGE:$SV_DIAG_DETAIL" in
                supervisor:pid-file-missing|supervisor:pid-dead-or-mismatch|supervisor:cmd-mismatch|\
                state:state-backoff|state:state-error|state:state-stopped|state:last-exit-*)
                    _vs_elapsed=$(( $(date +%s) - _vs_start ))
                    readiness_report_failure "$_vsi_inst" "$_vs_elapsed" "$_vs_try"
                    return 1
                    ;;
            esac
        fi
        if [ "$(date +%s)" -ge "$_vs_deadline" ]; then
            break
        fi
        sleep 1 &
        wait $! 2>/dev/null || true
    done
    READY_STAGE=${_vs_last_stage:-${READY_STAGE:-deadline}}
    READY_DETAIL=${_vs_last_detail:-${READY_DETAIL:-deadline-exceeded}}
    _vs_elapsed=$(( $(date +%s) - _vs_start ))
    readiness_report_failure "$_vsi_inst" "$_vs_elapsed" "$_vs_try"
    return 1
}

verify_service() {
    verify_service_instance "default"
}

recover_transaction() {
    if [ ! -f "$TRANSACTION_FILE" ]; then
        cleanup_finished_recovery_artifacts
        return 0
    fi
    read_transaction || return 0
    if [ -n "$TXN_FROM" ] && ! valid_version "$TXN_FROM"; then
        printf 'install.sh: refusing invalid transaction from version: %s\n' "$TXN_FROM" >&2
        return 1
    fi
    if [ -n "$TXN_TO" ] && ! valid_version "$TXN_TO"; then
        printf 'install.sh: refusing invalid transaction target version: %s\n' "$TXN_TO" >&2
        return 1
    fi
    if [ -n "$TXN_BACKUP" ] && ! valid_backup_name "$TXN_BACKUP"; then
        printf 'install.sh: refusing invalid transaction backup name: %s\n' "$TXN_BACKUP" >&2
        return 1
    fi
    if ! valid_instance_list_txn "$TXN_RUNNING_INSTANCES"; then
        printf 'install.sh: refusing invalid transaction running_instances: %s\n' "$TXN_RUNNING_INSTANCES" >&2
        return 1
    fi
    printf 'install.sh: recovering unfinished %s transaction (phase=%s, %s -> %s)\n' \
        "${TXN_OP:-operation}" "${TXN_PHASE:-unknown}" "${TXN_FROM:-none}" "${TXN_TO:-unknown}"
    if [ "$TXN_PHASE" != "committed" ] && [ "$TXN_SETTINGS_SNAPSHOT" = "1" ]; then
        if ! restore_settings_snapshot; then
            printf 'install.sh: cannot recover transaction: failed to restore settings snapshot %s\n' \
                "$SETTINGS_SNAPSHOT_FILE" >&2
            return 1
        fi
    fi
    if [ "$TXN_PHASE" = "committed" ]; then
        if ! valid_installed_version_dir "$TXN_TO"; then
            printf 'install.sh: cannot finish committed transaction: target version %s is missing\n' "$TXN_TO" >&2
            return 1
        fi
        if ! read_current_version_only || [ "$OLD_VER" != "$TXN_TO" ]; then
            if ! write_current "$TXN_TO"; then
                printf 'install.sh: cannot finish committed transaction: cannot write %s\n' "$CURRENT_FILE" >&2
                return 1
            fi
        fi
        if ! link_links_for "$TXN_TO"; then
            printf 'install.sh: cannot finish committed transaction: cannot update stable symlinks\n' >&2
            return 1
        fi
        if ! remove_transaction_file; then
            printf 'install.sh: cannot finish committed transaction: cannot remove %s\n' \
                "$TRANSACTION_FILE" >&2
            return 1
        fi
        cleanup_finished_recovery_artifacts
        sync 2>/dev/null || true
        return 0
    fi

    if [ -n "$TXN_FROM" ]; then
        _rt_probe_unverified=0
        if [ "$TXN_WAS_RUNNING" = "1" ]; then
            if ! readiness_probe_snapshot; then
                _rt_requires_helper=0
                if [ -r "$LIB_DIR/$TXN_FROM/manifest" ] &&                    grep -q '^PSIPHON_PROBE_SHA256=' "$LIB_DIR/$TXN_FROM/manifest" 2>/dev/null; then
                    _rt_requires_helper=1
                fi
                if [ "$_rt_requires_helper" = "1" ]; then
                    printf 'install.sh: cannot recover transaction: compatible SOCKS5 helper unavailable (%s)\n' \
                        "${HEALTH_PROBE_ERROR:-helper-missing}" >&2
                    return 1
                fi
                _rt_probe_unverified=1
                printf 'install.sh: warning: legacy transaction recovery has no compatible SOCKS5 helper; SOCKS5 readiness will not be reported as verified\n' >&2
            fi
        fi
        stop_service_minimal
        _rt_rb_ok=1
        if [ "$TXN_OP" = "rollback" ]; then
            # Manual rollback never moves/removes version dirs; keep target.
            :
        elif valid_backup_name "$TXN_BACKUP" && [ -d "$LIB_DIR/$TXN_BACKUP" ]; then
            if ! restore_backup_for_target "$TXN_TO" "$TXN_BACKUP"; then
                _rt_rb_ok=0
            fi
        elif [ -n "$TXN_BACKUP" ]; then
            if ! valid_installed_version_dir "$TXN_TO"; then
                _rt_rb_ok=0
            fi
        elif [ -z "$TXN_BACKUP" ] && [ "$TXN_TO" != "$TXN_FROM" ] && [ -n "$TXN_TO" ]; then
            # Target version did not exist before this transaction.
            rm -rf "${LIB_DIR:?}/${TXN_TO:?}" 2>/dev/null || true
            if [ -e "$LIB_DIR/$TXN_TO" ] || [ -L "$LIB_DIR/$TXN_TO" ]; then
                _rt_rb_ok=0
            fi
        fi
        if [ "$_rt_rb_ok" != "1" ]; then
            printf 'install.sh: cannot recover transaction: failed to restore backup/version state\n' >&2
            return 1
        fi
        if valid_installed_version_dir "$TXN_FROM"; then
            write_current "$TXN_FROM" || return 1
            link_links_for "$TXN_FROM" || return 1
            _rt_restarted=0
            if [ "$TXN_WAS_RUNNING" = "1" ]; then
                if start_service_minimal; then
                    if [ "$_rt_probe_unverified" = "1" ]; then
                        _rt_restarted=1
                    elif verify_service; then
                        _rt_restarted=1
                    else
                        printf 'install.sh: cannot recover transaction: service did not become viable after restarting %s\n' "$TXN_FROM" >&2
                        return 1
                    fi
                fi
            fi
            if [ -n "$TXN_RUNNING_INSTANCES" ] && [ -x "$INIT_DEST" ]; then
                for _rt_inst in $TXN_RUNNING_INSTANCES; do
                    if [ -r "$PREFIX/etc/psiphon/instances/$_rt_inst/settings.conf" ]; then
                        if ! PSIPHON_INSTANCE="$_rt_inst" PSIPHON_LOCK_HELD=0 PSIPHON_SKIP_RECOVERY=1 PSIPHON_MANUAL_START=1 \
                            "$INIT_DEST" start </dev/null >/dev/null 2>&1; then
                            printf 'install.sh: cannot recover transaction: failed to restart instance %s\n' "$_rt_inst" >&2
                            return 1
                        fi
                        if [ "$_rt_probe_unverified" != "1" ] && ! verify_service_instance "$_rt_inst"; then
                            printf 'install.sh: cannot recover transaction: instance %s did not become viable after restarting %s\n' "$_rt_inst" "$TXN_FROM" >&2
                            return 1
                        fi
                    fi
                done
            fi
            if ! remove_transaction_file; then
                printf 'install.sh: cannot finalize recovered transaction: cannot remove %s\n' \
                    "$TRANSACTION_FILE" >&2
                return 1
            fi
            cleanup_finished_recovery_artifacts
            sync 2>/dev/null || true
            if [ "$TXN_WAS_RUNNING" = "1" ]; then
                if [ "$_rt_restarted" = "1" ]; then
                    printf 'install.sh: recovered and restarted %s\n' "$TXN_FROM"
                else
                    printf 'install.sh: recovered %s but service restart failed\n' "$TXN_FROM" >&2
                fi
            else
                printf 'install.sh: recovered %s (service left stopped)\n' "$TXN_FROM"
            fi
            cleanup_stale_state
            return 0
        fi
        printf 'install.sh: cannot recover unfinished transaction: version %s is missing\n' "$TXN_FROM" >&2
        return 1
    fi

    # Fresh install interrupted before commit: remove partial pointer/links.
    stop_service_minimal
    if [ -n "$TXN_TO" ]; then
        rm -rf "${LIB_DIR:?}/${TXN_TO:?}" 2>/dev/null || true
        if [ -e "$LIB_DIR/$TXN_TO" ] || [ -L "$LIB_DIR/$TXN_TO" ]; then
            printf 'install.sh: cannot recover unfinished fresh install: failed to remove partial target %s\n' \
                "$TXN_TO" >&2
            return 1
        fi
    fi
    if [ -f "$CURRENT_FILE" ]; then
        rm -f "$CURRENT_FILE" 2>/dev/null || true
    fi
    rm -f "$BIN_DIR/psiphon" "$SBIN_DIR/psiphon-run" \
        "$SBIN_DIR/psiphon-supervisor" "$SBIN_DIR/psiphon-watchdog" \
        "$SBIN_DIR/psiphon-watchdogd" "$SBIN_DIR/psiphon-tunnel-core" \
        "$SBIN_DIR/psiphon-probe" \
        "$SBIN_DIR/psiphon-check-youtube" "$SBIN_DIR/psiphon-check-gemini" \
        "$SBIN_DIR/psiphon-check-custom" \
        "$SBIN_DIR/psiphon-ndm" \
        "$INIT_DEST" "$TEMPLATE_LINK" "$CONFIG_FILE" 2>/dev/null || true
    if [ "$TXN_SETTINGS_EXISTED" = "0" ]; then
        rm -f "$SETTINGS" 2>/dev/null || true
        rmdir "$SETTINGS_DIR" 2>/dev/null || true
    fi
    if [ "$TXN_DATA_EXISTED" = "0" ]; then
        rm -rf "$DATA_DIR" 2>/dev/null || true
        rmdir "$PREFIX/var/lib/psiphon" 2>/dev/null || true
    fi
    if ! remove_transaction_file; then
        printf 'install.sh: cannot recover unfinished fresh install: cannot remove %s\n' \
            "$TRANSACTION_FILE" >&2
        return 1
    fi
    cleanup_finished_recovery_artifacts
    sync 2>/dev/null || true
    cleanup_stale_state
    return 0
}

cleanup() {
    if [ -n "$CURL_PID" ]; then
        kill -TERM "$CURL_PID" 2>/dev/null || true
        CURL_PID=""
    fi
    if [ -n "$WORK_DIR" ]; then
        rm -rf "$WORK_DIR" 2>/dev/null || true
    fi
    if [ -n "$STAGE_DIR" ]; then
        rm -rf "$STAGE_DIR" 2>/dev/null || true
    fi
    if [ -n "${PSIPHON_UPDATE_TMP_DIR:-}" ]; then
        case "$PSIPHON_UPDATE_TMP_DIR" in
            "$TMPBASE"/psiphon-update.*)
                rm -rf "$PSIPHON_UPDATE_TMP_DIR" 2>/dev/null || true
                ;;
        esac
    fi
    if [ "$RUN_CREATED_LIB" = 1 ] && [ ! -e "$CURRENT_FILE" ] && [ ! -e "$TRANSACTION_FILE" ]; then
        rmdir "$LIB_DIR" 2>/dev/null || true
        rmdir "$PREFIX/lib" 2>/dev/null || true
    fi
    rm -f "$CURRENT_FILE.tmp.$$" \
        "$BIN_DIR/psiphon.tmp.$$" \
        "$SBIN_DIR/psiphon-run.tmp.$$" \
        "$SBIN_DIR/psiphon-supervisor.tmp.$$" \
        "$SBIN_DIR/psiphon-watchdog.tmp.$$" \
        "$SBIN_DIR/psiphon-watchdogd.tmp.$$" \
        "$SBIN_DIR/psiphon-check-youtube.tmp.$$" \
        "$SBIN_DIR/psiphon-check-gemini.tmp.$$" \
        "$SBIN_DIR/psiphon-check-custom.tmp.$$" \
        "$SBIN_DIR/psiphon-ndm.tmp.$$" \
        "$SBIN_DIR/psiphon-tunnel-core.tmp.$$" \
        "$INIT_DEST.tmp.$$" \
        "$TEMPLATE_LINK.tmp.$$" \
        "$SETTINGS.tmp.$$" 2>/dev/null || true
    ops_lock_release
}
trap cleanup 0

# Make Entware tools installed by opkg resolvable even when /opt/bin is not in
# the caller's PATH; mock dirs prepended by tests still take precedence.
PATH="$PATH:$PREFIX/bin:$PREFIX/sbin"
export PATH

# --- CLI flags (parsed and validated before anything is modified) -----------
REGION_FLAG=""
REGION_POOL_FLAG=""
HAVE_REGION=0
HAVE_POOL=0
PROFILE_FLAG=""
HAVE_PROFILE=0
TURBO_FLAG="0"
HAVE_TURBO=0
SEEK_GL_RU_FLAG="0"
HAVE_SEEK_GL_RU=0
PROTOCOL_POLICY_FLAG=""
HAVE_PROTOCOL_POLICY=0
DPI_PROTECTION_FLAG=""
HAVE_DPI_PROTECTION=0
SOCKS_FLAG="10810"
HAVE_SOCKS=0
HTTP_FLAG=""
HAVE_HTTP=0
WATCHDOG_FLAG="1"
HAVE_WATCHDOG=0
TARGET_VERSION=""
HAVE_VERSION_FLAG=0
UPDATE=0
FORCE=0

# Resolved settings for a fresh install / interactive answers.
RES_REGION=""
RES_SOCKS="10810"
RES_HTTP_ENABLED="0"
RES_HTTP_PORT="8080"
RES_WATCHDOG="1"

# Existing settings values (data-only read, never sourced).
EX_SOCKS_PORT=""
EX_HTTP_ENABLED=""
EX_HTTP_PORT=""

OLD_VER=""
ARCH=""
HAS_EXISTING_SETTINGS=0
DATA_DIR_EXISTED=0
OPKG_BIN=""
PROMPT_REPLY=""

usage() {
    cat <<'EOF'
usage: install.sh [options]
  --region CC|auto|CC1,CC2  exit country, auto, or comma-separated region pool
  --profile PROFILE         watchdog profile (lite|generic|google|youtube|gemini|aistudio|ai|custom)
  --turbo                   enable Turbo Mode (TURBO_MODE=1, BULK_TEST_MB=1)
  --seek-gl-ru              enable YouTube GL=RU seeking (SEEK_GL_RU=1, removes RU from DENY_REGIONS)
  --protocol-policy POLICY  protocol policy (dpi-auto|no-inproxy|direct-tcp)
  --dpi-protection MODE    DPI protection mode (default|experimental)
  --socks-port N            loopback SOCKS5 port (default 10810)
  --http-port N             enable loopback HTTP proxy on port N
  --no-watchdog             disable the watchdog (WATCHDOG_ENABLED=0)
  --version X               install package version X (default: latest release)
  --update                  update an existing install (no prompts, no config flags)
  --force                   reinstall/update even when already at target version
  --help                    show this help
EOF
}

usage_error() {
    printf 'install.sh: %s\n' "$*" >&2
    usage >&2
    exit 2
}

die() {
    printf 'install.sh: %s\n' "$*" >&2
    exit 1
}

trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# --- Validation helpers -----------------------------------------------------

valid_version() {
    case "$1" in
        ''|*[!0-9A-Za-z._-]*) return 1 ;;
    esac
    case "$1" in
        [0-9A-Za-z]*) return 0 ;;
        *) return 1 ;;
    esac
}

valid_port() {
    case "$1" in
        ''|*[!0-9]*|0*) return 1 ;;
    esac
    [ "$1" -ge 1 ] 2>/dev/null && [ "$1" -le 65535 ] 2>/dev/null
}

normalize_region() {
    REGION_OUT=""
    _nr_in=$1
    case "$_nr_in" in
        ''|auto) REGION_OUT=""; return 0 ;;
    esac
    case "$_nr_in" in
        [A-Za-z][A-Za-z]) ;;
        *) return 1 ;;
    esac
    REGION_OUT="$(printf '%s' "$_nr_in" | LC_ALL=C tr 'abcdefghijklmnopqrstuvwxyz' 'ABCDEFGHIJKLMNOPQRSTUVWXYZ')"
    return 0
}

normalize_region_pool() {
    REGION_POOL_OUT=""
    _nrp_raw="$(printf '%s' "$1" | LC_ALL=C tr 'abcdefghijklmnopqrstuvwxyz,	' 'ABCDEFGHIJKLMNOPQRSTUVWXYZ  ')"
    case "$_nrp_raw" in
        *[!ABCDEFGHIJKLMNOPQRSTUVWXYZ\ ]*) return 1 ;;
    esac
    _nrp_cnt=0
    for _nrp_c in $_nrp_raw; do
        case "$_nrp_c" in
            [A-Z][A-Z]) ;;
            *) return 1 ;;
        esac
        case " $REGION_POOL_OUT " in
            *" $_nrp_c "*) continue ;;
        esac
        _nrp_cnt=$((_nrp_cnt + 1))
        [ "$_nrp_cnt" -le 32 ] || return 1
        if [ -n "$REGION_POOL_OUT" ]; then
            REGION_POOL_OUT="$REGION_POOL_OUT $_nrp_c"
        else
            REGION_POOL_OUT="$_nrp_c"
        fi
    done
    [ "$_nrp_cnt" -ge 2 ] || return 1
    return 0
}

# --- Argument parsing -------------------------------------------------------

while [ "$#" -gt 0 ]; do
    case "$1" in
        --region)
            [ "$#" -ge 2 ] || usage_error "option --region requires an argument"
            if normalize_region "$2"; then
                REGION_FLAG="$REGION_OUT"
                REGION_POOL_FLAG=""
                HAVE_POOL=0
                HAVE_REGION=1
            elif normalize_region_pool "$2"; then
                REGION_FLAG=""
                REGION_POOL_FLAG="$REGION_POOL_OUT"
                HAVE_POOL=1
                HAVE_REGION=1
            else
                usage_error "invalid region: $2 (expected two letters, auto, or comma-separated list)"
            fi
            shift 2
            ;;
        --profile)
            [ "$#" -ge 2 ] || usage_error "option --profile requires an argument"
            case "$2" in
                lite|generic|google|youtube|gemini|aistudio|ai|custom) ;;
                *) usage_error "invalid profile: $2" ;;
            esac
            PROFILE_FLAG="$2"
            HAVE_PROFILE=1
            shift 2
            ;;
        --turbo)
            TURBO_FLAG="1"
            HAVE_TURBO=1
            shift
            ;;
        --seek-gl-ru)
            SEEK_GL_RU_FLAG="1"
            HAVE_SEEK_GL_RU=1
            shift
            ;;
        --protocol-policy)
            [ "$#" -ge 2 ] || usage_error "option --protocol-policy requires an argument"
            case "$2" in
                dpi-auto|no-inproxy|direct-tcp) ;;
                *) usage_error "invalid protocol policy: $2 (expected dpi-auto, no-inproxy or direct-tcp)" ;;
            esac
            PROTOCOL_POLICY_FLAG="$2"
            HAVE_PROTOCOL_POLICY=1
            shift 2
            ;;
        --dpi-protection)
            [ "$#" -ge 2 ] || usage_error "option --dpi-protection requires an argument"
            case "$2" in
                default|experimental) ;;
                *) usage_error "invalid DPI protection mode: $2 (expected default or experimental)" ;;
            esac
            DPI_PROTECTION_FLAG="$2"
            HAVE_DPI_PROTECTION=1
            shift 2
            ;;
        --socks-port)
            [ "$#" -ge 2 ] || usage_error "option --socks-port requires an argument"
            valid_port "$2" || usage_error "invalid SOCKS port: $2 (expected 1..65535 without leading zeros)"
            SOCKS_FLAG="$2"
            HAVE_SOCKS=1
            shift 2
            ;;
        --http-port)
            [ "$#" -ge 2 ] || usage_error "option --http-port requires an argument"
            valid_port "$2" || usage_error "invalid HTTP port: $2 (expected 1..65535 without leading zeros)"
            HTTP_FLAG="$2"
            HAVE_HTTP=1
            shift 2
            ;;
        --no-watchdog)
            WATCHDOG_FLAG="0"
            HAVE_WATCHDOG=1
            shift
            ;;
        --version)
            [ "$#" -ge 2 ] || usage_error "option --version requires an argument"
            _pv_in=$2
            _pv_in="${_pv_in#v}"
            valid_version "$_pv_in" || usage_error "invalid version: $2"
            TARGET_VERSION="$_pv_in"
            HAVE_VERSION_FLAG=1
            shift 2
            ;;
        --update)
            UPDATE=1
            shift
            ;;
        --force)
            FORCE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage_error "unknown argument: $1"
            ;;
    esac
done

if [ "$HAVE_SEEK_GL_RU" = 1 ]; then
    case "$PROFILE_FLAG" in
        gemini|aistudio|ai)
            usage_error "--seek-gl-ru cannot be combined with --profile $PROFILE_FLAG"
            ;;
    esac
fi

if [ "$UPDATE" = 1 ]; then
    if [ "$HAVE_REGION" = 1 ] || [ "$HAVE_SOCKS" = 1 ] || [ "$HAVE_HTTP" = 1 ] || \
       [ "$HAVE_WATCHDOG" = 1 ] || [ "$HAVE_PROFILE" = 1 ] || [ "$HAVE_TURBO" = 1 ] || \
       [ "$HAVE_SEEK_GL_RU" = 1 ] || [ "$HAVE_PROTOCOL_POLICY" = 1 ] || [ "$HAVE_DPI_PROTECTION" = 1 ]; then
        usage_error "--update cannot be combined with --region/--profile/--turbo/--seek-gl-ru/--protocol-policy/--dpi-protection/--socks-port/--http-port/--no-watchdog"
    fi
fi

# Data-only reader for the handful of keys used before any modification.
read_existing_ports() {
    EX_SOCKS_PORT=""
    EX_HTTP_ENABLED=""
    EX_HTTP_PORT=""
    EX_WATCHDOG_PROFILE=""
    EX_SEEK_GL_RU=""
    EX_CHECK_GEMINI=""
    EX_CHECK_AISTUDIO=""
    [ -r "$SETTINGS" ] || return 1
    _rep_line=""
    while IFS= read -r _rep_line || [ -n "$_rep_line" ]; do
        _rep_line="${_rep_line%"$CR"}"
        case "$_rep_line" in
            ''|'#'*) continue ;;
            *=*) ;;
            *) continue ;;
        esac
        _rep_key="${_rep_line%%=*}"
        _rep_val="${_rep_line#*=}"
        case "$_rep_val" in
            \"*\") _rep_val="${_rep_val#\"}"; _rep_val="${_rep_val%\"}" ;;
            \'*\') _rep_val="${_rep_val#\'}"; _rep_val="${_rep_val%\'}" ;;
        esac
        case "$_rep_key" in
            SOCKS_PORT) EX_SOCKS_PORT="$_rep_val" ;;
            HTTP_ENABLED) EX_HTTP_ENABLED="$_rep_val" ;;
            HTTP_PORT) EX_HTTP_PORT="$_rep_val" ;;
            WATCHDOG_PROFILE) EX_WATCHDOG_PROFILE="$_rep_val" ;;
            SEEK_GL_RU) EX_SEEK_GL_RU="$_rep_val" ;;
            CHECK_GEMINI) EX_CHECK_GEMINI="$_rep_val" ;;
            CHECK_AISTUDIO) EX_CHECK_AISTUDIO="$_rep_val" ;;
            *) ;;
        esac
    done < "$SETTINGS"
    return 0
}

# Explicit CLI flag self-conflict check before acquiring lock.
if [ "$HAVE_SOCKS" = 1 ] && [ "$HAVE_HTTP" = 1 ] && [ "$SOCKS_FLAG" = "$HTTP_FLAG" ]; then
    usage_error "SOCKS port and HTTP port must differ ($SOCKS_FLAG)"
fi

# --- Preflight --------------------------------------------------------------

if [ -z "${PSIPHON_ROOT:-}" ]; then
    _uid="$(id -u 2>/dev/null || true)"
    if [ "$_uid" != "0" ]; then
        die "must be run as root (id -u = ${_uid:-unknown})"
    fi
fi

if [ ! -d "$PREFIX" ] || [ ! -w "$PREFIX" ]; then
    die "$PREFIX must exist and be writable"
fi

ops_lock_acquire "install" || die "another operation is in progress; try again later"
recover_transaction || die "cannot recover unfinished update transaction"
cleanup_stale_state

# Read existing settings only AFTER recovery has finalized or rolled back any
# interrupted transaction (so partial fresh-install files are not misread).
HAS_EXISTING_SETTINGS=0
EX_SOCKS_PORT=""
EX_HTTP_ENABLED=""
EX_HTTP_PORT=""
EX_WATCHDOG_PROFILE=""
EX_SEEK_GL_RU=""
EX_CHECK_GEMINI=""
EX_CHECK_AISTUDIO=""
if [ -e "$SETTINGS" ]; then
    HAS_EXISTING_SETTINGS=1
    read_existing_ports || die "cannot read existing settings: $SETTINGS"
fi

if [ "$UPDATE" != 1 ] && [ "$HAS_EXISTING_SETTINGS" = 1 ]; then
    _eff_seek="$EX_SEEK_GL_RU"
    [ "$HAVE_SEEK_GL_RU" = 1 ] && _eff_seek="$SEEK_GL_RU_FLAG"
    _eff_prof="$EX_WATCHDOG_PROFILE"
    [ "$HAVE_PROFILE" = 1 ] && _eff_prof="$PROFILE_FLAG"
    if [ "$_eff_seek" = 1 ]; then
        case "$_eff_prof" in
            gemini|aistudio|ai)
                usage_error "SEEK_GL_RU=1 cannot be combined with WATCHDOG_PROFILE=$_eff_prof"
                ;;
        esac
        if [ "$HAVE_SEEK_GL_RU" = 1 ] && { [ "$EX_CHECK_GEMINI" = 1 ] || [ "$EX_CHECK_AISTUDIO" = 1 ]; }; then
            usage_error "--seek-gl-ru cannot be combined with existing CHECK_GEMINI=1 or CHECK_AISTUDIO=1"
        fi
    fi
fi

if [ "$UPDATE" != 1 ] && [ "$HAVE_POOL" = 1 ]; then
    _chk_deny="RU BY IR SY CU KP CN VE"
    if [ "$HAS_EXISTING_SETTINGS" = 1 ] && [ -r "$SETTINGS" ]; then
        _chk_deny_file="$(LC_ALL=C awk '
            /^DENY_REGIONS=/ {
                s = substr($0, index($0, "=") + 1)
                sub(/\r$/, "", s)
                if ((substr(s, 1, 1) == "\"" && substr(s, length(s), 1) == "\"" && length(s) >= 2) ||
                    (substr(s, 1, 1) == "\047" && substr(s, length(s), 1) == "\047" && length(s) >= 2)) {
                    s = substr(s, 2, length(s) - 2)
                }
                v = s
                seen = 1
            }
            END { if (seen) print "1:" v }
        ' "$SETTINGS" 2>/dev/null || true)"
        case "$_chk_deny_file" in
            1:*) _chk_deny="${_chk_deny_file#1:}" ;;
        esac
    fi
    _chk_deny="$(printf '%s' "$_chk_deny" | LC_ALL=C tr ',\011' '  ' | LC_ALL=C tr 'abcdefghijklmnopqrstuvwxyz' 'ABCDEFGHIJKLMNOPQRSTUVWXYZ')"
    _chk_allowed=0
    for _chk_tok in $REGION_POOL_FLAG; do
        if [ "$HAVE_SEEK_GL_RU" = 1 ] && [ "$_chk_tok" = "RU" ]; then
            _chk_allowed=1
            break
        fi
        case " $_chk_deny " in
            *" $_chk_tok "*) ;;
            *) _chk_allowed=1; break ;;
        esac
    done
    if [ "$_chk_allowed" != 1 ]; then
        usage_error "all REGION_POOL countries ($REGION_POOL_FLAG) are excluded by DENY_REGIONS"
    fi
fi

# SOCKS and HTTP ports must differ when HTTP is enabled (flags and preserved
# existing settings considered).
_eff_socks="$SOCKS_FLAG"
if [ "$HAVE_SOCKS" = 0 ] && valid_port "$EX_SOCKS_PORT"; then
    _eff_socks="$EX_SOCKS_PORT"
fi
_eff_http_enabled=0
_eff_http_port=""
if [ "$HAVE_HTTP" = 1 ]; then
    _eff_http_enabled=1
    _eff_http_port="$HTTP_FLAG"
elif [ "$HAS_EXISTING_SETTINGS" = 1 ] && [ "$EX_HTTP_ENABLED" = "1" ] && valid_port "$EX_HTTP_PORT"; then
    _eff_http_enabled=1
    _eff_http_port="$EX_HTTP_PORT"
fi
if [ "$_eff_http_enabled" = 1 ] && [ "$_eff_http_port" = "$_eff_socks" ]; then
    usage_error "SOCKS port and HTTP port must differ ($_eff_socks)"
fi

have_ca_bundle() {
    [ -r "$PREFIX/etc/ssl/certs/ca-certificates.crt" ] || \
        [ -r "/etc/ssl/certs/ca-certificates.crt" ]
}

OPKG_BIN=""
if _opkg_cmd="$(command -v opkg 2>/dev/null)" && [ -f "$_opkg_cmd" ] && [ -x "$_opkg_cmd" ]; then
    OPKG_BIN="$_opkg_cmd"
elif [ -f "$PREFIX/bin/opkg" ] && [ -x "$PREFIX/bin/opkg" ]; then
    OPKG_BIN="$PREFIX/bin/opkg"
fi

if [ -z "$OPKG_BIN" ]; then
    if [ -f "$PREFIX/bin/opkg" ] && command -v curl >/dev/null 2>&1 && have_ca_bundle; then
        echo "install.sh: warning: $PREFIX/bin/opkg is not executable; continuing with preinstalled curl and CA bundle" >&2
    elif [ -f "$PREFIX/bin/opkg" ]; then
        die "$PREFIX/bin/opkg is not executable and curl or CA bundle is missing; cannot install Entware prerequisites"
    else
        die "opkg not found (looked in PATH and $PREFIX/bin); is Entware installed?"
    fi
fi

if ! command -v curl >/dev/null 2>&1 || ! have_ca_bundle; then
    if [ -n "$OPKG_BIN" ]; then
        _opkg_err=""
        if ! _opkg_err="$("$OPKG_BIN" update </dev/null 2>&1)"; then
            echo "install.sh: warning: opkg update failed${_opkg_err:+: $_opkg_err}" >&2
        fi
        if ! _opkg_err="$("$OPKG_BIN" install curl ca-certificates </dev/null 2>&1)"; then
            echo "install.sh: warning: opkg install curl ca-certificates failed${_opkg_err:+: $_opkg_err}" >&2
        fi
    fi
fi
if ! command -v curl >/dev/null 2>&1; then
    die "curl is required but not found (opkg install curl failed)"
fi
if ! have_ca_bundle; then
    die "CA bundle is required but not found ($PREFIX/etc/ssl/certs/ca-certificates.crt or /etc/ssl/certs/ca-certificates.crt)"
fi

# Architecture detection: opkg print-architecture first, then uname -m.
if [ -n "$OPKG_BIN" ]; then
    _arch_out="$("$OPKG_BIN" print-architecture </dev/null 2>/dev/null || true)"
    for _tok in $_arch_out; do
        case "$_tok" in
            *aarch64*|*arm64*) ARCH="aarch64"; break ;;
            *armv7*) ARCH="armv7"; break ;;
            *mips64*) ;;
            *mipsel*|*mipsle*) ARCH="mipsel"; break ;;
            *mips*) ARCH="mips"; break ;;
        esac
    done
fi
if [ -z "$ARCH" ]; then
    _uname_m="$(uname -m 2>/dev/null || true)"
    case "$_uname_m" in
        aarch64|arm64) ARCH="aarch64" ;;
        armv7*) ARCH="armv7" ;;
        mipsel*|mipsle*) ARCH="mipsel" ;;
        mips)
            _opkg_file=""
            if [ -f "$PREFIX/bin/opkg" ]; then
                _opkg_file="$PREFIX/bin/opkg"
            elif [ -n "$OPKG_BIN" ]; then
                _opkg_file="$OPKG_BIN"
            fi
            if [ -n "$_opkg_file" ] && [ -r "$_opkg_file" ] && \
               command -v dd >/dev/null 2>&1 && command -v od >/dev/null 2>&1; then
                # BusyBox od (default build) supports only legacy formats such
                # as -b; GNU-only -A/-t/-j/-N are not available on Keenetic.
                _endian_oct="$(dd if="$_opkg_file" bs=1 skip=5 count=1 2>/dev/null | \
                    od -b 2>/dev/null | awk 'NF > 1 {
                        for (i = 2; i <= NF; i++) {
                            if ($i ~ /^[0-7][0-7][0-7]$/) { print $i; exit }
                        }
                    }')"
                case "$_endian_oct" in
                    ''|*[!0-7]*) _endian="" ;;
                    *)
                        _endian="$(awk -v o="$_endian_oct" 'BEGIN {
                            n = 0
                            for (i = 1; i <= length(o); i++) n = n * 8 + substr(o, i, 1)
                            print n
                        }')"
                        ;;
                esac
                case "$_endian" in
                    1) ARCH="mipsel" ;;
                    2) ARCH="mips" ;;
                    *) ARCH="" ;;
                esac
            fi
            ;;
        *)
            ARCH=""
            ;;
    esac
fi
if [ -z "$ARCH" ]; then
    die "unsupported architecture (opkg: ${_arch_out:-none}, uname -m: ${_uname_m:-unknown}; supported: aarch64 armv7 mipsel mips)"
fi

_avail="$(df -Pk "$PREFIX" 2>/dev/null | awk 'NR==2{print $4}' 2>/dev/null)"
case "$_avail" in
    ''|*[!0-9]*) _avail=0 ;;
esac
if [ "$_avail" -lt 51200 ]; then
    die "not enough free space in $PREFIX: ${_avail} KB available, need at least 51200 KB"
fi
_tmp_avail="$(df -Pk "$TMPBASE" 2>/dev/null | awk 'NR==2{print $4}' 2>/dev/null)"
case "$_tmp_avail" in
    ''|*[!0-9]*) _tmp_avail=0 ;;
esac
if [ "$_tmp_avail" -lt 20480 ]; then
    die "not enough free space in $TMPBASE: ${_tmp_avail} KB available, need at least 20480 KB"
fi

# --- Existing install / target version --------------------------------------

read_current_version() {
    OLD_VER=""
    [ -f "$CURRENT_FILE" ] || return 1
    IFS= read -r _cv < "$CURRENT_FILE" || [ -n "$_cv" ] || return 1
    _cv="${_cv%"$CR"}"
    valid_version "$_cv" || return 1
    [ -f "$LIB_DIR/$_cv/manifest" ] || return 1
    OLD_VER="$_cv"
    return 0
}
read_current_version || true

if [ "$UPDATE" = 1 ] && [ -z "$OLD_VER" ]; then
    die "no existing psiphon-keenetic installation found to update"
fi

# Record which directories already existed so a failed fresh install removes
# only what this run created.
PRE_BIN=0; [ -d "$BIN_DIR" ] && PRE_BIN=1
PRE_SBIN=0; [ -d "$SBIN_DIR" ] && PRE_SBIN=1
PRE_PREFIX_LIB=0; [ -d "$PREFIX/lib" ] && PRE_PREFIX_LIB=1
PRE_LIB=0; [ -d "$LIB_DIR" ] && PRE_LIB=1
PRE_PREFIX_ETC=0; [ -d "$PREFIX/etc" ] && PRE_PREFIX_ETC=1
PRE_INITDIR=0; [ -d "$PREFIX/etc/init.d" ] && PRE_INITDIR=1
PRE_SETTINGS_DIR=0; [ -d "$SETTINGS_DIR" ] && PRE_SETTINGS_DIR=1
PRE_PREFIX_VAR=0; [ -d "$PREFIX/var" ] && PRE_PREFIX_VAR=1
PRE_VAR_LIB=0; [ -d "$PREFIX/var/lib" ] && PRE_VAR_LIB=1
PRE_VAR_LIB_PSI=0; [ -d "$PREFIX/var/lib/psiphon" ] && PRE_VAR_LIB_PSI=1
PRE_TMPBASE=0; [ -d "$TMPBASE" ] && PRE_TMPBASE=1

if [ "$HAVE_VERSION_FLAG" = 0 ]; then
    ensure_work_dir || die "cannot create temporary directory under $TMPBASE"
    if ! fetch_url_to_file "$RELEASE_BASE_URL/latest/download/VERSION" "$WORK_DIR/VERSION"; then
        die "failed to download latest VERSION from $RELEASE_BASE_URL/latest/download/VERSION"
    fi
    _ver_lines="$(wc -l < "$WORK_DIR/VERSION" 2>/dev/null | tr -d ' \t\r\n')"
    case "$_ver_lines" in ''|*[!0-9]*) _ver_lines=99 ;; esac
    if [ "$_ver_lines" -gt 1 ]; then
        die "invalid downloaded VERSION file: expected a single line"
    fi
    _latest="$(sed -n '1p' "$WORK_DIR/VERSION" 2>/dev/null | tr -d ' \t\r')"
    _latest="${_latest#v}"
    valid_version "$_latest" || die "invalid version in downloaded VERSION file: $_latest"
    TARGET_VERSION="$_latest"
fi

if [ -n "$OLD_VER" ] && [ "$TARGET_VERSION" = "$OLD_VER" ] && [ "$FORCE" = 0 ]; then
    echo "already up to date ($OLD_VER)"
    exit 0
fi

# --- Interactive prompts (fresh install, no settings, usable /dev/tty) ------

TTY_OPEN=0

tty_usable() {
    ( : < /dev/tty > /dev/tty ) 2>/dev/null
}

# Open /dev/tty once for the whole wizard. The two dedicated descriptors avoid
# reopening the terminal for every prompt (which glues/skips prompts under
# BusyBox ash when the script itself arrives through a pipe on stdin).
open_tty() {
    [ "$TTY_OPEN" = 1 ] && return 0
    tty_usable || return 1
    exec 3</dev/tty 4>/dev/tty
    TTY_OPEN=1
    return 0
}

close_tty() {
    if [ "$TTY_OPEN" = 1 ]; then
        exec 3<&- 4>&-
        TTY_OPEN=0
    fi
}

tty_puts() {
    printf '%s\n' "$*" >&4
}

tty_prompt() {
    if [ "$UI_COLOR" = 1 ]; then
        printf '%s%s%s' "$UI_C_ACCENT" "$1" "$UI_C_RESET" >&4
    else
        printf '%s' "$1" >&4
    fi
}

# Read one line from /dev/tty. EOF (Ctrl-D) is never treated as "accept the
# default": it aborts the install so the next answer cannot shift into another
# prompt. A newline is always emitted to the terminal after the read.
tty_read_answer() {
    PROMPT_REPLY=""
    if ! IFS= read -r PROMPT_REPLY <&3; then
        printf '\n' >&4 2>/dev/null || true
        printf 'install.sh: input closed while waiting for an interactive answer; aborting.\n' >&2
        exit 1
    fi
    printf '\n' >&4 2>/dev/null || true
    PROMPT_REPLY="${PROMPT_REPLY%"$CR"}"
    return 0
}

prompt_region() {
    REGION_OUT=""
    tty_puts ""
    tty_puts "Step 1/4: Exit region"
    tty_puts "  Use a two-letter country code such as DE, NL or US, or 'auto' for automatic selection."
    while :; do
        tty_prompt "Exit region [auto]: "
        tty_read_answer
        if normalize_region "$PROMPT_REPLY"; then
            return 0
        fi
        tty_puts "Invalid region '$PROMPT_REPLY'. Enter two letters (for example DE) or 'auto'."
    done
}

prompt_socks() {
    SOCKS_OUT="10810"
    tty_puts ""
    tty_puts "Step 2/4: Local SOCKS5 port"
    tty_puts "  Psiphon serves SOCKS5 on 127.0.0.1 only (never on LAN or WAN)."
    while :; do
        tty_prompt "Local SOCKS5 port [10810]: "
        tty_read_answer
        _ps_val="$PROMPT_REPLY"
        [ -n "$_ps_val" ] || _ps_val="10810"
        if ! valid_port "$_ps_val"; then
            tty_puts "Invalid port '$PROMPT_REPLY'. Enter an integer from 1 to 65535."
            continue
        fi
        if [ "$RES_HTTP_ENABLED" = 1 ] && [ "$_ps_val" = "$RES_HTTP_PORT" ]; then
            tty_puts "SOCKS5 port and HTTP port must differ."
            continue
        fi
        SOCKS_OUT="$_ps_val"
        return 0
    done
}

prompt_http() {
    HTTP_ENABLED_OUT="0"
    HTTP_PORT_OUT="8080"
    tty_puts ""
    tty_puts "Step 3/4: Local HTTP proxy"
    tty_puts "  Optional HTTP proxy on 127.0.0.1 only. Enter a port, or leave empty to disable."
    while :; do
        tty_prompt "Local HTTP proxy port [disabled]: "
        tty_read_answer
        if [ -z "$PROMPT_REPLY" ]; then
            HTTP_ENABLED_OUT="0"
            HTTP_PORT_OUT="8080"
            return 0
        fi
        if ! valid_port "$PROMPT_REPLY"; then
            tty_puts "Invalid port '$PROMPT_REPLY'. Enter an integer from 1 to 65535, or leave empty to disable."
            continue
        fi
        if [ "$PROMPT_REPLY" = "$RES_SOCKS" ]; then
            tty_puts "HTTP port and SOCKS5 port must differ."
            continue
        fi
        HTTP_ENABLED_OUT="1"
        HTTP_PORT_OUT="$PROMPT_REPLY"
        return 0
    done
}

prompt_watchdog() {
    WATCHDOG_OUT="1"
    tty_puts ""
    tty_puts "Step 4/4: Watchdog"
    tty_puts "  Automatically checks the tunnel and rotates the exit IP when it fails."
    while :; do
        tty_prompt "Enable watchdog? [Y/n]: "
        tty_read_answer
        case "$PROMPT_REPLY" in
            ''|[Yy]|[Yy][Ee][Ss]) WATCHDOG_OUT="1"; return 0 ;;
            [Nn]|[Nn][Oo]) WATCHDOG_OUT="0"; return 0 ;;
            *) tty_puts "Please answer yes or no." ;;
        esac
    done
}

resolve_config() {
    RES_REGION="$REGION_FLAG"
    RES_SOCKS="$SOCKS_FLAG"
    if [ "$HAVE_HTTP" = 1 ]; then
        RES_HTTP_ENABLED="1"
        RES_HTTP_PORT="$HTTP_FLAG"
    else
        RES_HTTP_ENABLED="0"
        RES_HTTP_PORT="8080"
    fi
    RES_WATCHDOG="$WATCHDOG_FLAG"

    if [ "$UPDATE" = 1 ] || [ -n "$OLD_VER" ] || [ "$HAS_EXISTING_SETTINGS" = 1 ]; then
        return 0
    fi
    if [ "${PSIPHON_NONINTERACTIVE:-}" = "1" ]; then
        return 0
    fi
    if ! open_tty; then
        return 0
    fi

    if [ "$HAVE_REGION" = 0 ]; then
        prompt_region
        RES_REGION="$REGION_OUT"
    fi
    if [ "$HAVE_SOCKS" = 0 ]; then
        prompt_socks
        RES_SOCKS="$SOCKS_OUT"
    fi
    if [ "$HAVE_HTTP" = 0 ]; then
        prompt_http
        RES_HTTP_ENABLED="$HTTP_ENABLED_OUT"
        RES_HTTP_PORT="$HTTP_PORT_OUT"
    fi
    if [ "$HAVE_WATCHDOG" = 0 ]; then
        prompt_watchdog
        RES_WATCHDOG="$WATCHDOG_OUT"
    fi
    close_tty
    return 0
}

print_install_summary() {
    if [ "${UI_RICH:-0}" = 1 ]; then
        ui_card_begin "Installation summary"
        ui_card_row "Region" "${RES_REGION:-auto}"
        ui_card_row "SOCKS5" "127.0.0.1:${RES_SOCKS}"
        if [ "$RES_HTTP_ENABLED" = 1 ]; then
            ui_card_row "HTTP" "127.0.0.1:${RES_HTTP_PORT}"
        else
            ui_card_row "HTTP" "disabled"
        fi
        if [ "$RES_WATCHDOG" = 1 ]; then
            ui_card_row "Watchdog" "enabled"
        else
            ui_card_row "Watchdog" "disabled"
        fi
        ui_card_end
        return 0
    fi
    echo "Installation summary:"
    echo "  Region   : ${RES_REGION:-auto}"
    echo "  SOCKS5   : 127.0.0.1:${RES_SOCKS}"
    if [ "$RES_HTTP_ENABLED" = 1 ]; then
        echo "  HTTP     : 127.0.0.1:${RES_HTTP_PORT}"
    else
        echo "  HTTP     : disabled"
    fi
    if [ "$RES_WATCHDOG" = 1 ]; then
        echo "  Watchdog : enabled"
    else
        echo "  Watchdog : disabled"
    fi
}

resolve_config
if [ "$UPDATE" != 1 ] && [ -z "$OLD_VER" ] && [ "$HAS_EXISTING_SETTINGS" = 0 ]; then
    print_install_summary
fi

# --- Listener preflight (IPv4/IPv6/wildcard, own-vs-foreign distinction) ----

# Checks whether binding IPv4 127.0.0.1:<port> collides with a foreign LISTEN
# socket in /proc/net/tcp or /proc/net/tcp6.
# Args: $1=port $2=own_running(0|1) $3=own_client_pid $4=port_matches_existing(0|1)
# Returns: 0 = foreign conflict (sets PORT_CONFLICT_DESC), 1 = free/own, 2 = unknown.
port_conflict_check() {
    PORT_CONFLICT_DESC=""
    _pcc_port=$1
    _pcc_own_run=${2:-0}
    _pcc_own_pid=${3:-}
    _pcc_same_port=${4:-0}
    _pcc_hex="$(printf '%04X' "$_pcc_port" 2>/dev/null)" || return 2
    _pcc_v4ok=0
    _pcc_v6err=0
    _pcc_rows=""
    if [ -r "$NET_TCP_FILE" ]; then
        if _pcc_r4="$(awk -v p="$_pcc_hex" '
            NR > 1 {
                split($2, a, ":")
                if (toupper(a[2]) == p && toupper($4) == "0A") {
                    addr = toupper(a[1])
                    ino = ($10 ~ /^[0-9]+$/) ? $10 : "0"
                    if (addr == "00000000") print "wildcard IPv4_0.0.0.0 " ino
                    else if (addr == "0100007F" || addr == "7F000001") print "loopback IPv4_127.0.0.1 " ino
                }
            }
        ' "$NET_TCP_FILE" 2>/dev/null)"; then
            _pcc_v4ok=1
            [ -n "$_pcc_r4" ] && _pcc_rows="$_pcc_r4"
        fi
    fi
    if [ -r "$NET_TCP6_FILE" ]; then
        if _pcc_r6="$(awk -v p="$_pcc_hex" '
            NR > 1 {
                split($2, a, ":")
                if (toupper(a[2]) == p && toupper($4) == "0A") {
                    addr = toupper(a[1])
                    ino = ($10 ~ /^[0-9]+$/) ? $10 : "0"
                    if (addr == "00000000000000000000000000000000") print "wildcard IPv6_:: " ino
                    else if (addr == "0000000000000000FFFF000000000000" || addr == "00000000000000000000FFFF00000000") print "wildcard IPv6_::ffff:0.0.0.0 " ino
                    else if (addr == "0000000000000000FFFF00000100007F" || addr == "00000000000000000000FFFF7F000001") print "loopback IPv6_::ffff:127.0.0.1 " ino
                }
            }
        ' "$NET_TCP6_FILE" 2>/dev/null)"; then
            if [ -n "$_pcc_r6" ]; then
                if [ -n "$_pcc_rows" ]; then
                    _pcc_rows="${_pcc_rows}
${_pcc_r6}"
                else
                    _pcc_rows="$_pcc_r6"
                fi
            fi
        else
            _pcc_v6err=1
        fi
    fi
    if [ -z "$_pcc_rows" ]; then
        if [ "$_pcc_v4ok" = 1 ] && [ "$_pcc_v6err" = 0 ]; then
            return 1
        fi
        return 2
    fi

    _pcc_nl=$(printf '\n_')
    _pcc_nl=${_pcc_nl%_}
    _pcc_old_ifs=$IFS
    IFS=$_pcc_nl
    for _pcc_row in $_pcc_rows; do
        IFS=$_pcc_old_ifs
        # shellcheck disable=SC2086  # fixed 3-field awk output
        set -- $_pcc_row
        _pcc_kind=$1
        _pcc_label=$2
        _pcc_ino=$3
        if [ "$_pcc_kind" = "wildcard" ]; then
            PORT_CONFLICT_DESC="wildcard listener ($_pcc_label)"
            return 0
        fi
        # Loopback listener: check whether it belongs to our own running client.
        if [ "$_pcc_own_run" = 1 ]; then
            _pcc_own_rc=2
            if [ -n "$_pcc_own_pid" ] && [ "$_pcc_ino" != "0" ]; then
                _pcc_own_rc=0
                own_client_owns_inode "$_pcc_own_pid" "$_pcc_ino" || _pcc_own_rc=$?
            fi
            if [ "$_pcc_own_rc" = 0 ]; then
                continue
            elif [ "$_pcc_own_rc" = 1 ]; then
                PORT_CONFLICT_DESC="foreign loopback listener ($_pcc_label, inode $_pcc_ino)"
                return 0
            elif [ "$_pcc_same_port" = 1 ]; then
                # /proc/<pid>/fd unavailable (or mock inode 0) while keeping
                # the same port of our running service; S99psiphon start will
                # re-check after stopping the old instance.
                continue
            fi
        fi
        PORT_CONFLICT_DESC="loopback listener ($_pcc_label)"
        return 0
    done
    IFS=$_pcc_old_ifs
    if [ "$_pcc_v4ok" = 1 ] && [ "$_pcc_v6err" = 0 ]; then
        return 1
    fi
    return 2
}

_lc_own_running=0
_lc_own_client_pid=""
if pid_record_read "$SUP_PID_FILE" && cmd_matches_name "$REC_PID" "psiphon-supervisor"; then
    _lc_own_running=1
    if pid_record_read "$CLIENT_PID_FILE" && \
       { cmd_matches_name "$REC_PID" "psiphon-tunnel-core" || cmd_matches_name "$REC_PID" "psiphon-run"; }; then
        _lc_own_client_pid=$REC_PID
    fi
fi

_lc_socks="$RES_SOCKS"
_lc_http_enabled="$RES_HTTP_ENABLED"
_lc_http_port="$RES_HTTP_PORT"
if [ "$UPDATE" = 1 ] || [ "$HAS_EXISTING_SETTINGS" = 1 ]; then
    if [ "$HAVE_SOCKS" = 0 ] && valid_port "$EX_SOCKS_PORT"; then
        _lc_socks="$EX_SOCKS_PORT"
    fi
    if [ "$HAVE_HTTP" = 0 ]; then
        if [ "$EX_HTTP_ENABLED" = "1" ] && valid_port "$EX_HTTP_PORT"; then
            _lc_http_enabled=1
            _lc_http_port="$EX_HTTP_PORT"
        else
            _lc_http_enabled=0
        fi
    fi
fi

_lc_socks_same=0
if [ "$HAS_EXISTING_SETTINGS" = 1 ] && [ "$EX_SOCKS_PORT" = "$_lc_socks" ]; then
    _lc_socks_same=1
fi
_lc_http_same=0
if [ "$HAS_EXISTING_SETTINGS" = 1 ] && [ "$EX_HTTP_ENABLED" = "1" ] && [ "$EX_HTTP_PORT" = "$_lc_http_port" ]; then
    _lc_http_same=1
fi

_lc_warned=0
_lc_rc=0
port_conflict_check "$_lc_socks" "$_lc_own_running" "$_lc_own_client_pid" "$_lc_socks_same" || _lc_rc=$?
if [ "$_lc_rc" = 0 ]; then
    die "SOCKS5 port $_lc_socks is already in use by another process ($PORT_CONFLICT_DESC); choose another port or stop the conflicting service"
elif [ "$_lc_rc" = 2 ]; then
    printf 'install.sh: warning: cannot check listening ports (neither %s nor %s is readable)\n' \
        "$NET_TCP_FILE" "$NET_TCP6_FILE" >&2
    _lc_warned=1
fi
if [ "$_lc_http_enabled" = 1 ]; then
    _lc_rc=0
    port_conflict_check "$_lc_http_port" "$_lc_own_running" "$_lc_own_client_pid" "$_lc_http_same" || _lc_rc=$?
    if [ "$_lc_rc" = 0 ]; then
        die "HTTP port $_lc_http_port is already in use by another process ($PORT_CONFLICT_DESC); choose another port or stop the conflicting service"
    elif [ "$_lc_rc" = 2 ] && [ "$_lc_warned" = 0 ]; then
        printf 'install.sh: warning: cannot check listening ports (neither %s nor %s is readable)\n' \
            "$NET_TCP_FILE" "$NET_TCP6_FILE" >&2
    fi
fi

# --- Download and checksum verification -------------------------------------

ensure_work_dir || die "cannot create temporary directory under $TMPBASE"

download_file() {
    _df_url=$1
    _df_dest=$2
    printf 'install.sh: downloading %s\n' "$_df_url"
    if ! fetch_url_to_file "$_df_url" "$_df_dest"; then
        printf 'install.sh: failed to download %s\n' "$_df_url" >&2
        return 1
    fi
    if [ ! -s "$_df_dest" ]; then
        printf 'install.sh: downloaded file is empty: %s\n' "$_df_url" >&2
        return 1
    fi
    return 0
}

sha256_file() {
    _sf_file=$1
    if command -v sha256sum >/dev/null 2>&1; then
        _sf_out="$(sha256sum "$_sf_file" 2>/dev/null)" || return 1
        printf '%s\n' "$_sf_out" | awk '{print $1; exit}'
    elif command -v shasum >/dev/null 2>&1; then
        _sf_out="$(shasum -a 256 "$_sf_file" 2>/dev/null)" || return 1
        printf '%s\n' "$_sf_out" | awk '{print $1; exit}'
    elif command -v openssl >/dev/null 2>&1; then
        _sf_out="$(openssl dgst -sha256 "$_sf_file" 2>/dev/null)" || return 1
        printf '%s\n' "$_sf_out" | awk '{print $NF; exit}'
    else
        return 1
    fi
}

sha256_expected() {
    _se_file=$1
    _se_name=$2
    [ -r "$_se_file" ] || return 1
    awk -v want="$_se_name" '
        function hex64(s,    i, c) {
            if (length(s) != 64) return 0
            for (i = 1; i <= 64; i++) {
                c = substr(s, i, 1)
                if (c !~ /[0-9A-Fa-f]/) return 0
            }
            return 1
        }
        {
            line = $0
            sub(/\r$/, "", line)
            if (line ~ /^[ \t]*$/) next
            rest = line
            sub(/^[ \t]+/, "", rest)
            hash = rest
            sub(/[ \t].*$/, "", hash)
            if (!hex64(hash)) next
            name = rest
            sub(/^[0-9A-Fa-f]+[ \t]+\*?/, "", name)
            sub(/[ \t]+$/, "", name)
            if (name == want) {
                count++
                found = tolower(hash)
            }
        }
        END {
            if (count == 1) { print found; exit 0 }
            exit 1
        }
    ' "$_se_file" 2>/dev/null
}

sha256_has_entry() {
    _she_file=$1
    _she_name=$2
    [ -r "$_she_file" ] || return 1
    awk -v want="$_she_name" '
        {
            line = $0
            sub(/\r$/, "", line)
            if (line ~ /^[ \t]*$/) next
            rest = line
            sub(/^[ \t]+/, "", rest)
            name = rest
            sub(/^[^ \t]+[ \t]+\*?/, "", name)
            sub(/[ \t]+$/, "", name)
            if (name == want) { found = 1; exit 0 }
        }
        END { exit(found ? 0 : 1) }
    ' "$_she_file" 2>/dev/null
}

ARCHIVE_NAME="psiphon-keenetic-${TARGET_VERSION}-${ARCH}.tar.gz"
ASSET_BASE="$RELEASE_BASE_URL/download/v${TARGET_VERSION}"

download_file "$ASSET_BASE/SHA256SUMS" "$WORK_DIR/SHA256SUMS" || exit 1
download_file "$ASSET_BASE/$ARCHIVE_NAME" "$WORK_DIR/$ARCHIVE_NAME" || exit 1

VERSION_EXPECTED_SHA=""
if sha256_has_entry "$WORK_DIR/SHA256SUMS" "VERSION"; then
    VERSION_EXPECTED_SHA="$(sha256_expected "$WORK_DIR/SHA256SUMS" "VERSION" || true)"
    if [ -z "$VERSION_EXPECTED_SHA" ]; then
        die "SHA256SUMS has an invalid or duplicate entry for VERSION"
    fi
    if [ -f "$WORK_DIR/VERSION" ]; then
        if ! _ver_actual="$(sha256_file "$WORK_DIR/VERSION")"; then
            die "cannot compute SHA256 for VERSION (need sha256sum, shasum or openssl)"
        fi
        _ver_actual="$(printf '%s' "$_ver_actual" | tr 'A-F' 'a-f' | tr -d ' \t\r\n')"
        if [ "${#_ver_actual}" -ne 64 ] || [ "$_ver_actual" != "$VERSION_EXPECTED_SHA" ]; then
            die "checksum mismatch for VERSION (expected $VERSION_EXPECTED_SHA, got ${_ver_actual:-none})"
        fi
    fi
fi

_expected="$(sha256_expected "$WORK_DIR/SHA256SUMS" "$ARCHIVE_NAME" || true)"
if [ -z "$_expected" ]; then
    die "SHA256SUMS has no valid unique entry for $ARCHIVE_NAME"
fi
if ! _actual="$(sha256_file "$WORK_DIR/$ARCHIVE_NAME")"; then
    die "cannot compute SHA256 (need sha256sum, shasum or openssl)"
fi
_actual="$(printf '%s' "$_actual" | tr 'A-F' 'a-f' | tr -d ' \t\r\n')"
case "$_actual" in
    ''|*[!0-9a-f]*) die "invalid SHA256 output for $ARCHIVE_NAME" ;;
esac
if [ "${#_actual}" -ne 64 ] || [ "$_actual" != "$_expected" ]; then
    die "checksum mismatch for $ARCHIVE_NAME (expected $_expected, got ${_actual:-none})"
fi

# --- Extract into staging and validate --------------------------------------

ARCHIVE_ROOT_NAME="psiphon-keenetic-${TARGET_VERSION}-${ARCH}"

tar_error_detail() {
    _ted_file=$1
    [ -r "$_ted_file" ] || return 0
    _ted_line=""
    _ted_found=0
    while IFS= read -r _ted_line || [ -n "$_ted_line" ]; do
        _ted_line="${_ted_line%"$CR"}"
        [ -n "$_ted_line" ] || continue
        _ted_found=1
        break
    done < "$_ted_file"
    [ "$_ted_found" = 1 ] || return 0
    _ted_line="$(ui_sanitize "$_ted_line")"
    _ted_line="$(printf '%s' "$_ted_line" | cut -c1-160)"
    [ -n "$_ted_line" ] || return 0
    printf '%s' "$_ted_line"
}

tar_die() {
    _td_message=$1
    _td_errfile=$2
    _td_detail="$(tar_error_detail "$_td_errfile" 2>/dev/null || true)"
    if [ -n "$_td_detail" ]; then
        die "$_td_message: $_td_detail"
    fi
    die "$_td_message"
}

# Validate archive members before extraction: only regular files/directories
# under the expected single top-level directory, no absolute paths, no '..',
# no symlinks or hardlinks (prevents writes outside the staging directory).
if ! tar -tzf "$WORK_DIR/$ARCHIVE_NAME" > "$WORK_DIR/archive.list" 2> "$WORK_DIR/archive.list.err" </dev/null; then
    tar_die "failed to list archive $ARCHIVE_NAME" "$WORK_DIR/archive.list.err"
fi
if [ ! -s "$WORK_DIR/archive.list" ]; then
    die "archive $ARCHIVE_NAME is empty"
fi
_archive_bad=""
while IFS= read -r _ar_entry || [ -n "$_ar_entry" ]; do
    _ar_entry="${_ar_entry%"$CR"}"
    case "$_ar_entry" in
        ''|/*|*\\*|..|../*|*/..|*/../*)
            _archive_bad="unsafe path '$_ar_entry'"
            break
            ;;
    esac
    case "$_ar_entry" in
        "$ARCHIVE_ROOT_NAME"|"$ARCHIVE_ROOT_NAME"/*) ;;
        *)
            _archive_bad="unexpected path '$_ar_entry'"
            break
            ;;
    esac
done < "$WORK_DIR/archive.list"
if [ -n "$_archive_bad" ]; then
    die "unsafe archive layout in $ARCHIVE_NAME: $_archive_bad"
fi
if ! tar -tzvf "$WORK_DIR/$ARCHIVE_NAME" > "$WORK_DIR/archive.verbose" 2> "$WORK_DIR/archive.verbose.err" </dev/null; then
    tar_die "failed to inspect archive $ARCHIVE_NAME" "$WORK_DIR/archive.verbose.err"
fi
while IFS= read -r _ar_vline || [ -n "$_ar_vline" ]; do
    _ar_vline="${_ar_vline%"$CR"}"
    [ -n "$_ar_vline" ] || continue
    case "$_ar_vline" in
        -*|d*)
            # BusyBox tar marks hardlinks with a leading '-' (regular-file
            # mode) plus a " -> target" suffix in verbose listings; GNU/BSD
            # tar use an 'h' type. Reject the suffix too so hardlinks are
            # rejected with every tar implementation.
            case "$_ar_vline" in
                *" -> "*)
                    die "unsafe archive member type in $ARCHIVE_NAME: $(printf '%s' "$_ar_vline" | cut -c1-80)"
                    ;;
            esac
            ;;
        *)
            die "unsafe archive member type in $ARCHIVE_NAME: $(printf '%s' "$_ar_vline" | cut -c1-80)"
            ;;
    esac
done < "$WORK_DIR/archive.verbose"

mkdir -p "$LIB_DIR" 2>/dev/null || die "cannot create $LIB_DIR"
ensure_stage_dir || die "cannot create staging directory under $LIB_DIR"

if ! tar -xzf "$WORK_DIR/$ARCHIVE_NAME" -C "$STAGE_DIR" 2> "$WORK_DIR/archive.extract.err" </dev/null; then
    tar_die "failed to extract $ARCHIVE_NAME" "$WORK_DIR/archive.extract.err"
fi

_entry_count=0
for _entry in "$STAGE_DIR"/* "$STAGE_DIR"/.[!.]* "$STAGE_DIR"/..?*; do
    if [ -e "$_entry" ] || [ -L "$_entry" ]; then
        _entry_count=$((_entry_count + 1))
    fi
done
if [ "$_entry_count" != "1" ]; then
    die "invalid archive layout: expected a single top-level directory $ARCHIVE_ROOT_NAME/"
fi
NEW_ROOT="$STAGE_DIR/$ARCHIVE_ROOT_NAME"
if [ ! -d "$NEW_ROOT" ]; then
    die "invalid archive layout: missing top-level directory $ARCHIVE_ROOT_NAME/"
fi

for _rel in \
    bin/psiphon \
    lib/ui.sh \
    lib/i18n.sh \
    lib/countries.sh \
    lib/tui.sh \
    lib/report.sh \
    lib/speedtest.sh \
    sbin/psiphon-run \
    sbin/psiphon-supervisor \
    sbin/psiphon-watchdog \
    sbin/psiphon-watchdogd \
    sbin/psiphon-tunnel-core \
    sbin/psiphon-probe \
    etc/init.d/S99psiphon \
    etc/psiphon/settings.conf \
    etc/psiphon/psiphon.config.in \
    LICENSE \
    manifest \
    VERSION
do
    if [ ! -f "$NEW_ROOT/$_rel" ]; then
        die "invalid archive: missing required file $_rel"
    fi
done
for _rel in \
    bin/psiphon \
    sbin/psiphon-run \
    sbin/psiphon-supervisor \
    sbin/psiphon-watchdog \
    sbin/psiphon-watchdogd \
    sbin/psiphon-tunnel-core \
    sbin/psiphon-probe \
    etc/init.d/S99psiphon
do
    if [ ! -x "$NEW_ROOT/$_rel" ]; then
        die "invalid archive: $_rel is not executable"
    fi
done
for _rel in sbin/psiphon-check-youtube sbin/psiphon-check-gemini sbin/psiphon-check-custom sbin/psiphon-ndm; do
    if [ -f "$NEW_ROOT/$_rel" ] && [ ! -x "$NEW_ROOT/$_rel" ]; then
        die "invalid archive: $_rel is not executable"
    fi
done

_mf_format=""
_mf_pkg=""
_mf_arch=""
_mf_probe_sha=""
_mf_line=""
while IFS= read -r _mf_line || [ -n "$_mf_line" ]; do
    _mf_line="${_mf_line%"$CR"}"
    case "$_mf_line" in
        ''|'#'*) continue ;;
        *=*) ;;
        *) continue ;;
    esac
    _mf_key="${_mf_line%%=*}"
    _mf_val="${_mf_line#*=}"
    case "$_mf_key" in
        FORMAT_VERSION) _mf_format="$_mf_val" ;;
        PACKAGE_VERSION) _mf_pkg="$_mf_val" ;;
        ARCH) _mf_arch="$_mf_val" ;;
        PSIPHON_PROBE_SHA256) _mf_probe_sha="$_mf_val" ;;
        *) ;;
    esac
done < "$NEW_ROOT/manifest"
if [ "$_mf_format" != "1" ]; then
    die "invalid archive manifest: FORMAT_VERSION must be 1 (got '${_mf_format}')"
fi
if [ "$_mf_pkg" != "$TARGET_VERSION" ]; then
    die "invalid archive manifest: PACKAGE_VERSION '${_mf_pkg}' does not match $TARGET_VERSION"
fi
if [ "$_mf_arch" != "$ARCH" ]; then
    die "invalid archive manifest: ARCH '${_mf_arch}' does not match $ARCH"
fi
_mf_probe_sha="$(printf '%s' "$_mf_probe_sha" | tr 'A-F' 'a-f' | tr -d ' \t\r\n')"
case "$_mf_probe_sha" in
    ''|*[!0-9a-f]*) die "invalid archive manifest: invalid or missing PSIPHON_PROBE_SHA256" ;;
esac
if [ "${#_mf_probe_sha}" -ne 64 ]; then
    die "invalid archive manifest: invalid PSIPHON_PROBE_SHA256 length"
fi

_ar_ver_lines="$(wc -l < "$NEW_ROOT/VERSION" 2>/dev/null | tr -d ' \t\r\n')"
case "$_ar_ver_lines" in ''|*[!0-9]*) _ar_ver_lines=99 ;; esac
if [ "$_ar_ver_lines" -gt 1 ]; then
    die "invalid archive VERSION file: expected a single line"
fi
_ar_ver="$(sed -n '1p' "$NEW_ROOT/VERSION" 2>/dev/null | tr -d ' \t\r')"
_ar_ver="${_ar_ver#v}"
if [ "$_ar_ver" != "$TARGET_VERSION" ]; then
    die "invalid archive VERSION file: '${_ar_ver}' does not match $TARGET_VERSION"
fi
if [ -n "${VERSION_EXPECTED_SHA:-}" ]; then
    if ! _ar_ver_sha="$(sha256_file "$NEW_ROOT/VERSION")"; then
        die "cannot compute SHA256 for archive VERSION"
    fi
    _ar_ver_sha="$(printf '%s' "$_ar_ver_sha" | tr 'A-F' 'a-f' | tr -d ' \t\r\n')"
    if [ "${#_ar_ver_sha}" -ne 64 ] || [ "$_ar_ver_sha" != "$VERSION_EXPECTED_SHA" ]; then
        die "checksum mismatch for archive VERSION (expected $VERSION_EXPECTED_SHA, got ${_ar_ver_sha:-none})"
    fi
fi

# The bundled psiphon-probe helper implements the local SOCKS5 readiness
# handshake. Verify its integrity against the archive manifest and its
# operational capability before staging a private copy for activation/rollback.
if ! _ar_probe_sha="$(sha256_file "$NEW_ROOT/sbin/psiphon-probe")"; then
    die "cannot compute SHA256 for archive psiphon-probe"
fi
_ar_probe_sha="$(printf '%s' "$_ar_probe_sha" | tr 'A-F' 'a-f' | tr -d ' \t\r\n')"
if [ "${#_ar_probe_sha}" -ne 64 ] || [ "$_ar_probe_sha" != "$_mf_probe_sha" ]; then
    die "checksum mismatch for archive psiphon-probe (expected $_mf_probe_sha, got ${_ar_probe_sha:-none})"
fi
STAGED_PROBE_BIN="$WORK_DIR/psiphon-probe"
if ! cp "$NEW_ROOT/sbin/psiphon-probe" "$STAGED_PROBE_BIN" 2>/dev/null; then
    die "cannot stage psiphon-probe helper"
fi
if ! chmod 700 "$STAGED_PROBE_BIN" 2>/dev/null; then
    die "cannot set mode on staged psiphon-probe helper"
fi
if ! _ar_probe_copy_sha="$(sha256_file "$STAGED_PROBE_BIN")"; then
    die "cannot verify staged psiphon-probe helper"
fi
_ar_probe_copy_sha="$(printf '%s' "$_ar_probe_copy_sha" | tr 'A-F' 'a-f' | tr -d ' \t\r\n')"
if [ "$_ar_probe_copy_sha" != "$_mf_probe_sha" ]; then
    die "staged psiphon-probe helper checksum mismatch"
fi
if ! health_probe_supports_socks5 "$STAGED_PROBE_BIN"; then
    die "archive psiphon-probe helper is incompatible (requires capability $HEALTH_PROBE_CAPABILITY)"
fi

fresh_cleanup_after_failure() {
    rm -f "$CURRENT_FILE" 2>/dev/null || true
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
    if [ "$HAS_EXISTING_SETTINGS" = 0 ]; then
        rm -f "$SETTINGS" 2>/dev/null || true
        if [ "$PRE_SETTINGS_DIR" = 0 ]; then
            rmdir "$SETTINGS_DIR" 2>/dev/null || true
        fi
    fi
    if [ "$DATA_DIR_EXISTED" = 0 ]; then
        rm -rf "$DATA_DIR" 2>/dev/null || true
        if [ "$PRE_VAR_LIB_PSI" = 0 ]; then
            rmdir "$PREFIX/var/lib/psiphon" 2>/dev/null || true
        fi
        if [ "$PRE_VAR_LIB" = 0 ]; then
            rmdir "$PREFIX/var/lib" 2>/dev/null || true
        fi
        if [ "$PRE_PREFIX_VAR" = 0 ]; then
            rmdir "$PREFIX/var" 2>/dev/null || true
        fi
    fi
    if [ -n "$STAGE_DIR" ]; then
        rm -rf "$STAGE_DIR" 2>/dev/null || true
        STAGE_DIR=""
    fi
    if [ -n "$WORK_DIR" ]; then
        rm -rf "$WORK_DIR" 2>/dev/null || true
        WORK_DIR=""
    fi
    if [ -n "$TXN_TO" ]; then
        rm -rf "${LIB_DIR:?}/${TXN_TO:?}" 2>/dev/null || true
        if [ -e "$LIB_DIR/$TXN_TO" ] || [ -L "$LIB_DIR/$TXN_TO" ]; then
            printf 'install.sh: cannot finalize fresh rollback: failed to remove partial target %s\n' \
                "$TXN_TO" >&2
            return 1
        fi
    fi
    if ! remove_transaction_file; then
        printf 'install.sh: cannot finalize fresh rollback: cannot remove %s\n' \
            "$TRANSACTION_FILE" >&2
        return 1
    fi
    cleanup_finished_recovery_artifacts
    sync 2>/dev/null || true
    if [ "$PRE_LIB" = 0 ]; then
        rmdir "$LIB_DIR" 2>/dev/null || true
    fi
    if [ "$PRE_PREFIX_LIB" = 0 ]; then
        rmdir "$PREFIX/lib" 2>/dev/null || true
    fi
    if [ "$PRE_INITDIR" = 0 ]; then
        rmdir "$PREFIX/etc/init.d" 2>/dev/null || true
    fi
    if [ "$PRE_PREFIX_ETC" = 0 ]; then
        rmdir "$PREFIX/etc" 2>/dev/null || true
    fi
    if [ "$PRE_BIN" = 0 ]; then
        rmdir "$BIN_DIR" 2>/dev/null || true
    fi
    if [ "$PRE_SBIN" = 0 ]; then
        rmdir "$SBIN_DIR" 2>/dev/null || true
    fi
    rm -rf "$TMPBASE/psiphon" 2>/dev/null || true
    if [ "$PRE_TMPBASE" = 0 ]; then
        rmdir "$TMPBASE" 2>/dev/null || true
    fi
    return 0
}

_activate_failed() {
    _af_msg=$1
    printf 'install.sh: %s\n' "$_af_msg" >&2
    if [ -x "$INIT_DEST" ]; then
        (unset PSIPHON_INSTANCE; "$INIT_DEST" stop </dev/null >/dev/null 2>&1) || true
    fi
    stop_service_minimal

    _rb_ok=1
    if [ "$TXN_SETTINGS_SNAPSHOT" = "1" ]; then
        if ! restore_settings_snapshot; then
            printf 'install.sh: failed to restore settings snapshot %s\n' "$SETTINGS_SNAPSHOT_FILE" >&2
            _rb_ok=0
        fi
    fi

    if [ "$TXN_FRESH" = 1 ] || [ -z "$TXN_FROM" ]; then
        if [ "$_rb_ok" = 1 ] && fresh_cleanup_after_failure; then
            exit 1
        fi
        echo "update failed; rollback failed" >&2
        echo "update failed; rollback failed"
        exit 1
    fi

    if valid_backup_name "$TXN_BACKUP" && [ -d "$LIB_DIR/$TXN_BACKUP" ]; then
        restore_backup_for_target "$TXN_TO" "$TXN_BACKUP" || _rb_ok=0
    elif [ -n "$TXN_BACKUP" ]; then
        if ! valid_installed_version_dir "$TXN_TO"; then
            _rb_ok=0
        fi
    elif [ -z "$TXN_BACKUP" ] && [ "$TXN_TO" != "$TXN_FROM" ] && [ -n "$TXN_TO" ]; then
        rm -rf "${LIB_DIR:?}/${TXN_TO:?}" 2>/dev/null || true
        if [ -e "$LIB_DIR/$TXN_TO" ] || [ -L "$LIB_DIR/$TXN_TO" ]; then
            _rb_ok=0
        fi
    fi

    if [ "$_rb_ok" = 1 ]; then
        if valid_installed_version_dir "$TXN_FROM"; then
            write_current "$TXN_FROM" || _rb_ok=0
            link_links_for "$TXN_FROM" || _rb_ok=0
        else
            _rb_ok=0
        fi
    fi
    if [ "$_rb_ok" = 1 ] && [ "$TXN_WAS_RUNNING" = "1" ]; then
        READINESS_PROBE_PREFER=""
        if [ -n "${TXN_FROM:-}" ] && [ -f "$LIB_DIR/$TXN_FROM/sbin/psiphon-probe" ] && \
           health_probe_supports_socks5 "$LIB_DIR/$TXN_FROM/sbin/psiphon-probe"; then
            READINESS_PROBE_PREFER="$LIB_DIR/$TXN_FROM/sbin/psiphon-probe"
        fi
        if start_service_minimal && verify_service; then
            :
        else
            _rb_ok=0
        fi
    fi
    if [ "$_rb_ok" = 1 ] && [ -n "${WAS_RUNNING_INSTANCES:-}" ]; then
        for _rb_inst in $WAS_RUNNING_INSTANCES; do
            PSIPHON_INSTANCE="$_rb_inst" PSIPHON_LOCK_HELD=0 PSIPHON_SKIP_RECOVERY=1 PSIPHON_MANUAL_START=1 \
                "$INIT_DEST" start </dev/null >/dev/null 2>&1 || _rb_ok=0
            if [ "$_rb_ok" = 1 ] && ! verify_service_instance "$_rb_inst"; then
                _rb_ok=0
            fi
        done
    fi
    if [ -n "$STAGE_DIR" ]; then
        rm -rf "$STAGE_DIR" 2>/dev/null || true
        STAGE_DIR=""
    fi
    if [ "$_rb_ok" = 1 ]; then
        if ! remove_transaction_file; then
            printf 'install.sh: cannot finalize rollback: cannot remove %s\n' \
                "$TRANSACTION_FILE" >&2
            _rb_ok=0
        fi
    fi
    if [ "$_rb_ok" = 1 ]; then
        cleanup_finished_recovery_artifacts
        sync 2>/dev/null || true
        cleanup_stale_state
        echo "update failed; rolled back to $TXN_FROM"
    else
        echo "update failed; rollback failed" >&2
        echo "update failed; rollback failed"
    fi
    exit 1
}

WAS_RUNNING_INSTANCES=""
if [ -x "$INIT_DEST" ] && pid_record_read "$SUP_PID_FILE" && \
   cmd_matches_name "$REC_PID" "psiphon-supervisor"; then
    WAS_RUNNING=1
else
    WAS_RUNNING=0
fi
if [ -d "$ROOT/tmp/psiphon/instances" ]; then
    for _wri_dir in "$ROOT/tmp/psiphon/instances"/*; do
        [ -d "$_wri_dir" ] || continue
        _wri_name=${_wri_dir##*/}
        case "$_wri_name" in
            default|all|current|tmp|instances|*[!a-z0-9_-]*|-*|_*|.*) continue ;;
        esac
        if pid_record_read "$_wri_dir/run/supervisor.pid" && \
           cmd_matches_name "$REC_PID" "psiphon-supervisor"; then
            if [ -n "$WAS_RUNNING_INSTANCES" ]; then
                WAS_RUNNING_INSTANCES="$WAS_RUNNING_INSTANCES $_wri_name"
            else
                WAS_RUNNING_INSTANCES="$_wri_name"
            fi
        fi
    done
fi

if [ -n "$OLD_VER" ]; then
    SHOULD_START=$WAS_RUNNING
else
    SHOULD_START=1
fi

# Record which directories already existed so a failed fresh install removes
# only what this run created.
PRE_BIN=0; [ -d "$BIN_DIR" ] && PRE_BIN=1
PRE_SBIN=0; [ -d "$SBIN_DIR" ] && PRE_SBIN=1
PRE_PREFIX_LIB=0; [ -d "$PREFIX/lib" ] && PRE_PREFIX_LIB=1
PRE_LIB=0; [ -d "$LIB_DIR" ] && PRE_LIB=1
PRE_PREFIX_ETC=0; [ -d "$PREFIX/etc" ] && PRE_PREFIX_ETC=1
PRE_INITDIR=0; [ -d "$PREFIX/etc/init.d" ] && PRE_INITDIR=1
PRE_SETTINGS_DIR=0; [ -d "$SETTINGS_DIR" ] && PRE_SETTINGS_DIR=1
PRE_PREFIX_VAR=0; [ -d "$PREFIX/var" ] && PRE_PREFIX_VAR=1
PRE_VAR_LIB=0; [ -d "$PREFIX/var/lib" ] && PRE_VAR_LIB=1
PRE_VAR_LIB_PSI=0; [ -d "$PREFIX/var/lib/psiphon" ] && PRE_VAR_LIB_PSI=1
PRE_TMPBASE=0; [ -d "$TMPBASE" ] && PRE_TMPBASE=1
[ -d "$DATA_DIR" ] && DATA_DIR_EXISTED=1

TXN_TO="$TARGET_VERSION"
TXN_FROM="$OLD_VER"
TXN_OP="update"
TXN_FRESH=0
if [ -z "$TXN_FROM" ]; then
    TXN_OP="install"
    TXN_FRESH=1
fi
TXN_WAS_RUNNING=$WAS_RUNNING
TXN_RUNNING_INSTANCES=$WAS_RUNNING_INSTANCES
TXN_SETTINGS_EXISTED=0
[ "$HAS_EXISTING_SETTINGS" = 1 ] && TXN_SETTINGS_EXISTED=1
TXN_DATA_EXISTED=$DATA_DIR_EXISTED
TXN_SETTINGS_SNAPSHOT=0
if [ "$HAS_EXISTING_SETTINGS" = 1 ] && [ "$UPDATE" = 0 ]; then
    if ! save_settings_snapshot; then
        die "cannot snapshot existing settings to $SETTINGS_SNAPSHOT_FILE"
    fi
    TXN_SETTINGS_SNAPSHOT=1
fi
TXN_BACKUP=""
OLD_BACKUP=""
if [ -d "$LIB_DIR/$TARGET_VERSION" ]; then
    _ob_n=0
    OLD_BACKUP="$LIB_DIR/.old.$$"
    while [ -e "$OLD_BACKUP" ]; do
        _ob_n=$((_ob_n + 1))
        OLD_BACKUP="$LIB_DIR/.old.$$.$_ob_n"
    done
    TXN_BACKUP="${OLD_BACKUP##*/}"
fi
TXN_PHASE="prepared"
write_transaction || {
    remove_settings_snapshot
    die "cannot write update transaction record in $LIB_DIR"
}

# --- Stop existing service, prepare settings/data ---------------------------

if [ "$WAS_RUNNING" = 1 ] || [ -n "$WAS_RUNNING_INSTANCES" ] || [ -x "$INIT_DEST" ]; then
    if [ -x "$INIT_DEST" ]; then
        if ! (unset PSIPHON_INSTANCE; "$INIT_DEST" stop </dev/null >/dev/null 2>&1); then
            _activate_failed "failed to stop running service before activation"
        fi
    else
        stop_service_minimal
    fi
fi

set_setting() {
    _ss_key=$1
    _ss_val=$2
    _ss_dir="${SETTINGS%/*}"
    if [ "$_ss_dir" = "$SETTINGS" ]; then
        _ss_dir="."
    fi
    mkdir -p "$_ss_dir" 2>/dev/null || {
        printf 'install.sh: cannot create settings directory %s\n' "$_ss_dir" >&2
        return 1
    }
    _ss_tmp=$(umask 077; mktemp "${SETTINGS}.tmp.XXXXXX" 2>/dev/null) || _ss_tmp="$SETTINGS.tmp.$$"
    if [ -r "$SETTINGS" ]; then
        if ! PSIPHON_SET_VAL="$_ss_val" awk -v k="$_ss_key" '
            BEGIN { done = 0; v = ENVIRON["PSIPHON_SET_VAL"] }
            {
                if (index($0, k "=") == 1) {
                    if (!done) {
                        print k "=" v
                        done = 1
                    }
                    next
                }
                print
            }
            END {
                if (!done) {
                    print k "=" v
                }
            }
        ' "$SETTINGS" > "$_ss_tmp"; then
            rm -f "$_ss_tmp"
            return 1
        fi
    else
        if ! printf '%s=%s\n' "$_ss_key" "$_ss_val" > "$_ss_tmp"; then
            rm -f "$_ss_tmp"
            return 1
        fi
    fi
    if ! chmod 600 "$_ss_tmp" 2>/dev/null; then
        rm -f "$_ss_tmp"
        return 1
    fi
    if ! mv -f "$_ss_tmp" "$SETTINGS" 2>/dev/null; then
        rm -f "$_ss_tmp"
        return 1
    fi
    return 0
}

strip_ru_from_deny_regions() {
    _srdr_file=$1
    LC_ALL=C awk '
        BEGIN { s = "RU BY IR SY CU KP CN VE"; seen = 0 }
        /^DENY_REGIONS=/ {
            if (++seen > 1) exit 2
            s = substr($0, index($0, "=") + 1)
            sub(/\r$/, "", s)
            if ((substr(s, 1, 1) == "\"" && substr(s, length(s), 1) == "\"" && length(s) >= 2) ||
                (substr(s, 1, 1) == "\047" && substr(s, length(s), 1) == "\047" && length(s) >= 2)) {
                s = substr(s, 2, length(s) - 2)
            }
        }
        END {
            n = split(s, a, /[ \t,]+/)
            sep = ""
            for (i = 1; i <= n; i++) {
                if (a[i] == "") continue
                tok = toupper(a[i])
                if (tok !~ /^[A-Z][A-Z]$/) exit 2
                if (tok == "RU" || (tok in seen_tok)) continue
                seen_tok[tok] = 1
                printf "%s%s", sep, tok
                sep = " "
            }
        }
    ' "$_srdr_file"
}

mkdir -p "$SETTINGS_DIR" 2>/dev/null || _activate_failed "cannot create $SETTINGS_DIR"

if [ "$HAS_EXISTING_SETTINGS" = 0 ] && [ "$UPDATE" = 0 ]; then
    cp "$NEW_ROOT/etc/psiphon/settings.conf" "$SETTINGS" 2>/dev/null || _activate_failed "cannot install settings.conf"
    chmod 600 "$SETTINGS" 2>/dev/null || _activate_failed "cannot chmod settings.conf"
    set_setting EGRESS_REGION "\"$RES_REGION\"" || _activate_failed "cannot write EGRESS_REGION"
    if [ "$HAVE_POOL" = 1 ]; then
        set_setting REGION_POOL "\"$REGION_POOL_FLAG\"" || _activate_failed "cannot write REGION_POOL"
    fi
    if [ "$HAVE_PROFILE" = 1 ]; then
        set_setting WATCHDOG_PROFILE "$PROFILE_FLAG" || _activate_failed "cannot write WATCHDOG_PROFILE"
    fi
    if [ "$HAVE_TURBO" = 1 ]; then
        set_setting BULK_TEST_MB 1 || _activate_failed "cannot write BULK_TEST_MB"
        set_setting TURBO_MODE "$TURBO_FLAG" || _activate_failed "cannot write TURBO_MODE"
    fi
    if [ "$HAVE_SEEK_GL_RU" = 1 ]; then
        _new_deny=$(strip_ru_from_deny_regions "$SETTINGS") || _activate_failed "invalid DENY_REGIONS in $SETTINGS"
        set_setting SEEK_GL_RU "$SEEK_GL_RU_FLAG" || _activate_failed "cannot write SEEK_GL_RU"
        set_setting DENY_REGIONS "\"$_new_deny\"" || _activate_failed "cannot write DENY_REGIONS"
    fi
    if [ "$HAVE_PROTOCOL_POLICY" = 1 ]; then
        set_setting PROTOCOL_POLICY "\"$PROTOCOL_POLICY_FLAG\"" || _activate_failed "cannot write PROTOCOL_POLICY"
    fi
    if [ "$HAVE_DPI_PROTECTION" = 1 ]; then
        set_setting DPI_PROTECTION "\"$DPI_PROTECTION_FLAG\"" || _activate_failed "cannot write DPI_PROTECTION"
    fi
    set_setting SOCKS_PORT "$RES_SOCKS" || _activate_failed "cannot write SOCKS_PORT"
    set_setting HTTP_ENABLED "$RES_HTTP_ENABLED" || _activate_failed "cannot write HTTP_ENABLED"
    set_setting HTTP_PORT "$RES_HTTP_PORT" || _activate_failed "cannot write HTTP_PORT"
    set_setting WATCHDOG_ENABLED "$RES_WATCHDOG" || _activate_failed "cannot write WATCHDOG_ENABLED"
elif [ "$HAS_EXISTING_SETTINGS" = 1 ] && [ "$UPDATE" != 1 ]; then
    if [ "$HAVE_REGION" = 1 ]; then
        set_setting EGRESS_REGION "\"$REGION_FLAG\"" || _activate_failed "cannot write EGRESS_REGION"
        _pool_out=""
        [ "$HAVE_POOL" = 1 ] && _pool_out="$REGION_POOL_FLAG"
        set_setting REGION_POOL "\"$_pool_out\"" || _activate_failed "cannot write REGION_POOL"
        rm -f "$ROOT/tmp/psiphon/state/region.state" 2>/dev/null || true
    fi
    if [ "$HAVE_PROFILE" = 1 ]; then
        set_setting WATCHDOG_PROFILE "$PROFILE_FLAG" || _activate_failed "cannot write WATCHDOG_PROFILE"
    fi
    if [ "$HAVE_TURBO" = 1 ]; then
        set_setting BULK_TEST_MB 1 || _activate_failed "cannot write BULK_TEST_MB"
        set_setting TURBO_MODE "$TURBO_FLAG" || _activate_failed "cannot write TURBO_MODE"
    fi
    if [ "$HAVE_SEEK_GL_RU" = 1 ]; then
        _new_deny=$(strip_ru_from_deny_regions "$SETTINGS") || _activate_failed "invalid DENY_REGIONS in $SETTINGS"
        set_setting SEEK_GL_RU "$SEEK_GL_RU_FLAG" || _activate_failed "cannot write SEEK_GL_RU"
        set_setting DENY_REGIONS "\"$_new_deny\"" || _activate_failed "cannot write DENY_REGIONS"
    fi
    if [ "$HAVE_PROTOCOL_POLICY" = 1 ]; then
        set_setting PROTOCOL_POLICY "\"$PROTOCOL_POLICY_FLAG\"" || _activate_failed "cannot write PROTOCOL_POLICY"
    fi
    if [ "$HAVE_DPI_PROTECTION" = 1 ]; then
        set_setting DPI_PROTECTION "\"$DPI_PROTECTION_FLAG\"" || _activate_failed "cannot write DPI_PROTECTION"
    fi
    if [ "$HAVE_SOCKS" = 1 ]; then
        set_setting SOCKS_PORT "$SOCKS_FLAG" || _activate_failed "cannot write SOCKS_PORT"
    fi
    if [ "$HAVE_HTTP" = 1 ]; then
        set_setting HTTP_ENABLED 1 || _activate_failed "cannot write HTTP_ENABLED"
        set_setting HTTP_PORT "$HTTP_FLAG" || _activate_failed "cannot write HTTP_PORT"
    fi
    if [ "$HAVE_WATCHDOG" = 1 ]; then
        set_setting WATCHDOG_ENABLED "$WATCHDOG_FLAG" || _activate_failed "cannot write WATCHDOG_ENABLED"
    fi
fi

mkdir -p "$DATA_DIR" 2>/dev/null || _activate_failed "cannot create data directory $DATA_DIR"
chmod 700 "$DATA_DIR" 2>/dev/null || _activate_failed "cannot chmod data directory $DATA_DIR"

# --- Activation: backup, move, pointer, links -------------------------------

TXN_PHASE="activating"
write_transaction || _activate_failed "cannot update transaction state"

if [ -d "$LIB_DIR/$TARGET_VERSION" ]; then
    rm -rf "$OLD_BACKUP" 2>/dev/null || true
    if ! mv "$LIB_DIR/$TARGET_VERSION" "$OLD_BACKUP" 2>/dev/null; then
        _activate_failed "cannot back up existing $LIB_DIR/$TARGET_VERSION"
    fi
fi

if ! mv "$NEW_ROOT" "$LIB_DIR/$TARGET_VERSION" 2>/dev/null; then
    _activate_failed "cannot install $LIB_DIR/$TARGET_VERSION"
fi
rm -rf "$STAGE_DIR" 2>/dev/null || true
STAGE_DIR=""

if ! write_current "$TARGET_VERSION"; then
    _activate_failed "cannot write $CURRENT_FILE"
fi
if ! link_links_for "$TARGET_VERSION"; then
    _activate_failed "cannot create stable symlinks"
fi

# --- Start and verify viability ---------------------------------------------

if [ ! -x "$INIT_DEST" ]; then
    _activate_failed "installed init script is missing or not executable: $INIT_DEST"
fi
if ! PSIPHON_INSTANCE=default PSIPHON_MANUAL_START=1 "$INIT_DEST" start </dev/null >/dev/null 2>&1; then
    _activate_failed "service failed to start with psiphon-keenetic $TARGET_VERSION"
fi
if ! verify_service; then
    _activate_failed "service did not become viable with psiphon-keenetic $TARGET_VERSION"
fi
if [ "$SHOULD_START" != 1 ]; then
    # The service was stopped before the update. It was started briefly only
    # to verify the new version; return it to the original stopped state.
    PSIPHON_INSTANCE=default "$INIT_DEST" stop </dev/null >/dev/null 2>&1 || true
    if pid_record_read "$SUP_PID_FILE" && \
       cmd_matches_name "$REC_PID" "psiphon-supervisor"; then
        stop_tracked_pid_minimal "$SUP_PID_FILE" "psiphon-supervisor" ""
    fi
    if pid_record_read "$CLIENT_PID_FILE"; then
        stop_tracked_pid_minimal "$CLIENT_PID_FILE" "psiphon-tunnel-core" "psiphon-run"
    fi
fi
for _act_inst in $WAS_RUNNING_INSTANCES; do
    if ! PSIPHON_INSTANCE="$_act_inst" PSIPHON_LOCK_HELD=0 PSIPHON_SKIP_RECOVERY=1 PSIPHON_MANUAL_START=1 \
         "$INIT_DEST" start </dev/null >/dev/null 2>&1; then
        _activate_failed "instance $_act_inst failed to restart with psiphon-keenetic $TARGET_VERSION"
    fi
    if ! verify_service_instance "$_act_inst"; then
        _activate_failed "instance $_act_inst did not become viable with psiphon-keenetic $TARGET_VERSION"
    fi
done

TXN_PHASE="committed"
write_transaction || _activate_failed "cannot commit update transaction"

# --- Success cleanup --------------------------------------------------------

PREV_VER=""
if [ -n "$OLD_VER" ] && [ "$OLD_VER" != "$TARGET_VERSION" ]; then
    PREV_VER="$OLD_VER"
fi
if [ -z "$PREV_VER" ]; then
    for _pd in "$LIB_DIR"/*; do
        [ -d "$_pd" ] || continue
        _pv=${_pd##*/}
        case "$_pv" in .*) continue ;; esac
        [ "$_pv" = "$TARGET_VERSION" ] && continue
        if valid_installed_version_dir "$_pv"; then
            PREV_VER="$_pv"
            break
        fi
    done
fi
if [ -n "$OLD_BACKUP" ]; then
    rm -rf "$OLD_BACKUP" 2>/dev/null || true
    OLD_BACKUP=""
fi
if [ -n "$STAGE_DIR" ]; then
    rm -rf "$STAGE_DIR" 2>/dev/null || true
    STAGE_DIR=""
fi
for _pd in "$LIB_DIR"/*; do
    if [ ! -d "$_pd" ] || [ -L "$_pd" ]; then
        continue
    fi
    _pv=${_pd##*/}
    case "$_pv" in
        .*) continue ;;
    esac
    [ "$_pv" = "$TARGET_VERSION" ] && continue
    if [ -n "$PREV_VER" ] && [ "$_pv" = "$PREV_VER" ]; then
        continue
    fi
    rm -rf "$_pd" 2>/dev/null || true
done
for _pd in "$LIB_DIR"/.old.* "$LIB_DIR"/.backup.*; do
    if [ -e "$_pd" ] || [ -L "$_pd" ]; then
        rm -rf "$_pd" 2>/dev/null || true
    fi
done
if ! remove_transaction_file; then
    printf 'install.sh: cannot finalize installation: cannot remove %s\n' \
        "$TRANSACTION_FILE" >&2
    exit 1
fi
cleanup_finished_recovery_artifacts
sync 2>/dev/null || true

if [ -n "$OLD_VER" ]; then
    echo "updated psiphon-keenetic $OLD_VER -> $TARGET_VERSION"
    if [ "$SHOULD_START" != 1 ]; then
        echo "psiphon: service was stopped before update; left stopped"
    fi
else
    echo "installed psiphon-keenetic $TARGET_VERSION ($ARCH)"
fi
exit 0
