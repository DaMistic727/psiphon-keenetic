#!/bin/sh
# shellcheck disable=SC2034
# Local diagnostic report generation with sensitive-data masking.
# Requires lib/ui.sh (ui_sanitize_stream) and backend variables/functions from
# bin/psiphon; never performs network requests.

report_mask_stream() {
    _rms_sq=$(printf "'")
    LC_ALL=C awk -v sq="$_rms_sq" '
        function mask_ipv4(s,    out, m, o) {
            out = ""
            while (match(s, /[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?/)) {
                m = substr(s, RSTART, RLENGTH)
                out = out substr(s, 1, RSTART - 1)
                if (m == "127.0.0.1") {
                    out = out m
                } else {
                    split(m, o, ".")
                    out = out o[1] "." o[2] ".*.*"
                }
                s = substr(s, RSTART + RLENGTH)
            }
            return out s
        }
        function mask_mac(s,    out, m) {
            out = ""
            while (match(s, /[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]/)) {
                out = out substr(s, 1, RSTART - 1) "xx:xx:xx:xx:xx:xx"
                s = substr(s, RSTART + RLENGTH)
            }
            return out s
        }
        function mask_ipv6_token(t,    n, parts, c) {
            if (t == "::1" || t == "::") return t
            if (index(t, ":") == 0) return t
            if (t ~ /^[0-9]+:[0-9]+:[0-9]+$/) return t
            if (t !~ /^[0-9A-Fa-f:]+$/) return t
            c = gsub(/:/, ":", t)
            if (c < 2) return t
            n = split(t, parts, ":")
            if (n >= 2 && parts[1] != "" && parts[2] != "") return parts[1] ":" parts[2] "::..."
            if (parts[1] != "") return parts[1] "::..."
            return "::..."
        }
        function mask_ipv6(s,    out, m, tok) {
            out = ""
            while (match(s, /[0-9A-Fa-f:]{4,}/)) {
                m = substr(s, RSTART, RLENGTH)
                tok = mask_ipv6_token(m)
                out = out substr(s, 1, RSTART - 1) tok
                s = substr(s, RSTART + RLENGTH)
            }
            return out s
        }
        function sep_pos(rest,    j, c) {
            j = 1
            while (j <= length(rest)) {
                c = substr(rest, j, 1)
                if (c == " " || c == "\"" || c == sq) { j++; continue }
                if (c == ":" || c == "=") return j
                return 0
            }
            return 0
        }
        function mask_kv(s, key,    low, idx, pre, rest, j, k, q, c, v, out) {
            out = ""
            low = tolower(s)
            while ((idx = index(low, key)) > 0) {
                pre = substr(s, 1, idx - 1)
                rest = substr(s, idx + length(key))
                j = sep_pos(rest)
                if (j > 0) {
                    k = j + 1
                    while (k <= length(rest) && substr(rest, k, 1) == " ") k++
                    if (k <= length(rest)) {
                        c = substr(rest, k, 1)
                        if (c == "\"" || c == sq) {
                            q = c
                            v = k + 1
                            while (v <= length(rest)) {
                                c = substr(rest, v, 1)
                                if (c == "\\") { v += 2; continue }
                                if (c == q) { v++; break }
                                v++
                            }
                            if (v > k + 1) {
                                out = out pre key substr(rest, 1, k - 1) q "***" q
                                s = substr(rest, v)
                                low = tolower(s)
                                continue
                            }
                        } else if (c != " " && c != "," && c != "&" && c != ";" && c != "}" && c != "]" && c != "\"") {
                            v = k
                            while (v <= length(rest) && substr(rest, v, 1) !~ /[ ,&;}\]"]/) v++
                            if (v > k) {
                                out = out pre key substr(rest, 1, k - 1) "***"
                                s = substr(rest, v)
                                low = tolower(s)
                                continue
                            }
                        }
                    }
                }
                out = out pre key
                s = substr(s, idx + length(key))
                low = tolower(s)
            }
            return out s
        }
        {
            line = $0
            if (index(line, "ClientAddress") > 0) next
            line = mask_mac(line)
            line = mask_ipv4(line)
            line = mask_ipv6(line)
            low = tolower(line)
            if (low ~ /"?(authorization|proxy-authorization)"?[ ]*:/) {
                sub(/:.*/, ": ***", line)
            }
            line = mask_kv(line, "token")
            line = mask_kv(line, "password")
            line = mask_kv(line, "secret")
            line = mask_kv(line, "key")
            print line
        }
    '
}

report_sanitize_mask() {
    if [ "${UI_INITIALIZED:-0}" = 1 ]; then
        ui_sanitize_stream | report_mask_stream
    else
        report_mask_stream
    fi
}

report_emit_section() {
    _res_title=$1
    printf '%s\n' "== $_res_title =="
}

# Exact no-clobber publication (no directory interpretation): `link` fails
# with EEXIST for an existing file, directory or symlink and never follows it.
# Fail closed if neither `link` nor `ln -T` is available: plain ln may create
# the link inside a destination directory.
report_publish_link() {
    _rpl_src=$1
    _rpl_dst=$2
    if command -v link >/dev/null 2>&1; then
        link "$_rpl_src" "$_rpl_dst" 2>/dev/null
        return $?
    fi
    ln -T "$_rpl_src" "$_rpl_dst" 2>/dev/null
}

# Removes only our regular, non-symlink temporary file if a directory race
# moved it inside the destination directory. Returns 0 when dst is a real
# directory (publication must be treated as failed).
_report_force_cleanup_nested() {
    _rfc_dst=$1
    _rfc_base=$2
    if [ -d "$_rfc_dst" ] && [ ! -L "$_rfc_dst" ]; then
        if [ -f "$_rfc_dst/$_rfc_base" ] && [ ! -L "$_rfc_dst/$_rfc_base" ]; then
            rm -f "$_rfc_dst/$_rfc_base" 2>/dev/null || true
        fi
        return 0
    fi
    return 1
}

# Atomic exact-path replacement for --force. BusyBox/GNU `mv -T` never moves
# into a directory; BSD/macOS lacks -T and uses `-h` (never follow symlinks)
# plus directory guards and nested-temp cleanup for the remaining race.
report_publish_force() {
    _rpf_src=$1
    _rpf_dst=$2
    _rpf_base=${_rpf_src##*/}
    _rpf_out=$(mv -f -T "$_rpf_src" "$_rpf_dst" 2>&1)
    _rpf_rc=$?
    if [ "$_rpf_rc" = 0 ]; then
        if [ -f "$_rpf_dst" ] && [ ! -L "$_rpf_dst" ]; then
            return 0
        fi
        _report_force_cleanup_nested "$_rpf_dst" "$_rpf_base" || true
        return 1
    fi
    case "$_rpf_out" in
        *"illegal option"*|*"unrecognized option"*|*"invalid option"*|*"unknown option"*)
            if [ -d "$_rpf_dst" ] && [ ! -L "$_rpf_dst" ]; then
                return 1
            fi
            if ! mv -f -h "$_rpf_src" "$_rpf_dst" 2>/dev/null; then
                return 1
            fi
            if _report_force_cleanup_nested "$_rpf_dst" "$_rpf_base"; then
                return 1
            fi
            if [ ! -f "$_rpf_dst" ] || [ -L "$_rpf_dst" ]; then
                return 1
            fi
            return 0
            ;;
    esac
    if [ -L "$_rpf_dst" ] && [ -d "$_rpf_dst" ]; then
        if ln -f -T "$_rpf_src" "$_rpf_dst" 2>/dev/null; then
            if [ -f "$_rpf_dst" ] && [ ! -L "$_rpf_dst" ]; then
                rm -f "$_rpf_src" 2>/dev/null || true
                return 0
            fi
            _report_force_cleanup_nested "$_rpf_dst" "$_rpf_base" || true
            return 1
        fi
        if ln -f -h "$_rpf_src" "$_rpf_dst" 2>/dev/null; then
            if [ -f "$_rpf_dst" ] && [ ! -L "$_rpf_dst" ]; then
                rm -f "$_rpf_src" 2>/dev/null || true
                return 0
            fi
            _report_force_cleanup_nested "$_rpf_dst" "$_rpf_base" || true
            return 1
        fi
    fi
    return 1
}

# Usage: report_generate OUTPUT_FILE FORCE(0|1)
report_generate() {
    _rg_out=$1
    _rg_force=${2:-0}
    if [ -z "$_rg_out" ]; then
        echo "psiphon: report output path is required" >&2
        return 1
    fi
    case "$_rg_out" in
        */)
            echo "psiphon: invalid report output path" >&2
            return 1 ;;
        *'
'*|*"$CR"*) echo "psiphon: invalid report output path" >&2; return 1 ;;
    esac
    if [ -d "$_rg_out" ] && [ ! -L "$_rg_out" ]; then
        echo "psiphon: report output path is a directory: $_rg_out" >&2
        return 1
    fi
    if [ -e "$_rg_out" ] && [ "$_rg_force" != 1 ]; then
        echo "psiphon: report already exists: $_rg_out" >&2
        return 1
    fi
    _rg_dir=${_rg_out%/*}
    if [ "$_rg_dir" = "$_rg_out" ]; then
        _rg_dir=.
    fi
    if ! (umask 077; mkdir -p "$_rg_dir") 2>/dev/null; then
        echo "psiphon: cannot create report directory: $_rg_dir" >&2
        return 1
    fi
    _rg_tmp=$(umask 077; mktemp "${_rg_out}.tmp.XXXXXX" 2>/dev/null) || {
        echo "psiphon: cannot write report file: $_rg_out" >&2
        return 1
    }
    REPORT_TMP="$_rg_tmp"
    {
        printf 'psiphon-keenetic diagnostic report\n'
        printf 'Generated locally; not uploaded to any service.\n'
        printf 'UTC generated: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S%z')"
        printf '\n'

        report_emit_section "version"
        if read_installed_version 2>/dev/null; then
            printf 'installed=%s\n' "$CLI_INSTALLED_VER"
        fi
        load_settings 2>/dev/null || true
        printf 'config.valid=%s\n' "$(settings_validation_check >/dev/null 2>&1 && printf 1 || printf 0)"
        printf '\n'

        report_emit_section "status"
        _rg_status=$(compute_status 2>/dev/null || true; compute_status_extras 2>/dev/null || true; print_status_kv 2>/dev/null || true)
        printf '%s\n' "$_rg_status" | report_sanitize_mask
        printf '\n'

        report_emit_section "settings"
        _rg_schema=$(load_settings 2>/dev/null || true; config_schema_print 2>/dev/null || true)
        printf '%s\n' "$_rg_schema" | awk -F '\t' '
            BEGIN { OFS = "\t" }
            ($1 == "CUSTOM_CHECK_URL" || $1 == "CUSTOM_CHECK_EXPECT_SUBSTR") && $2 != "" {
                $2 = "[redacted]"
            }
            { print }
        ' | report_sanitize_mask
        printf '\n'

        report_emit_section "doctor"
        _rg_doctor=$(do_doctor 2>&1 || true)
        printf '%s\n' "$_rg_doctor" | report_sanitize_mask
        printf '\n'

        report_emit_section "logs"
        for _rg_lf in "$CLIENT_LOG" "$SUPERVISOR_LOG" "$WATCHDOG_LOG"; do
            printf -- '-- %s (last 100 lines) --\n' "$_rg_lf"
            if [ -r "$_rg_lf" ]; then
                tail -n 100 "$_rg_lf" 2>/dev/null | report_sanitize_mask
            else
                printf '(missing)\n'
            fi
        done
    } > "$_rg_tmp" 2>/dev/null || {
        rm -f "$_rg_tmp" 2>/dev/null || true
        REPORT_TMP=""
        echo "psiphon: failed to write report" >&2
        return 1
    }
    chmod 600 "$_rg_tmp" 2>/dev/null || true
    if [ "$_rg_force" = 1 ]; then
        if ! report_publish_force "$_rg_tmp" "$_rg_out"; then
            rm -f "$_rg_tmp" 2>/dev/null || true
            REPORT_TMP=""
            if [ -d "$_rg_out" ] && [ ! -L "$_rg_out" ]; then
                echo "psiphon: report output path is a directory: $_rg_out" >&2
            else
                echo "psiphon: cannot install report file: $_rg_out" >&2
            fi
            return 1
        fi
    else
        if ! report_publish_link "$_rg_tmp" "$_rg_out"; then
            rm -f "$_rg_tmp" 2>/dev/null || true
            REPORT_TMP=""
            if [ -d "$_rg_out" ] && [ ! -L "$_rg_out" ]; then
                echo "psiphon: report output path is a directory: $_rg_out" >&2
            elif [ -e "$_rg_out" ] || [ -L "$_rg_out" ]; then
                echo "psiphon: report already exists: $_rg_out" >&2
            else
                echo "psiphon: cannot install report file: $_rg_out" >&2
            fi
            return 1
        fi
        rm -f "$_rg_tmp" 2>/dev/null || true
    fi
    REPORT_TMP=""
    printf 'psiphon: report saved to %s\n' "$_rg_out"
    return 0
}
