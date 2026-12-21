#!/bin/sh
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

# Prints visible display width. ASCII fast path avoids any fork.
ui_width() {
    _uiw_in=${1:-}
    if [ -z "$_uiw_in" ]; then
        printf '0'
        return 0
    fi
    if [ "$UI_MB_LOCALE" != 1 ]; then
        case "$_uiw_in" in
            *[![:print:]]*)
                ;;
            *)
                printf '%s' "${#_uiw_in}"
                return 0
                ;;
        esac
    fi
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
    if [ "$UI_MB_LOCALE" != 1 ]; then
        case "$_uit_in" in
            *[![:print:]]*)
                ;;
            *)
                if [ "${#_uit_in}" -le "$_uit_w" ]; then
                    printf '%s' "$_uit_in"
                    return 0
                fi
                ;;
        esac
    fi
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
