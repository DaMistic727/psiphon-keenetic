#!/bin/sh
# shellcheck disable=SC2034  # NOTICE_* globals are consumed by callers
# Shared POSIX awk parser for Psiphon core notices (NoticeConnectedServerRegion,
# NoticeTunnels, NoticeAvailableEgressRegions).
# Trusted internal library; sourced only by bin/psiphon and sbin/psiphon-watchdog.

# Parses fresh NoticeConnectedServerRegion and NoticeTunnels from log files,
# ignoring notices preceding the latest "psiphon-run: starting " marker or
# outside [min_ep, max_ep]. A subsequent Tunnels count=0 clears serverRegion.
# Usage: notices_parse_connection_logs <min_ep> <max_ep> <file1> [file2 ...]
# Sets: NOTICE_SERVER_REGION, NOTICE_ACTIVE_TUNNELS
notices_parse_connection_logs() {
    NOTICE_SERVER_REGION=""
    NOTICE_ACTIVE_TUNNELS=""
    _npcl_min=$1
    _npcl_max=$2
    shift 2
    [ "$#" -ge 1 ] || return 1
    _npcl_out=$(LC_ALL=C awk -v min_ep="$_npcl_min" -v max_ep="$_npcl_max" '
        function days_from_civil(y, m, d,    era, yoe, doy, doe) {
            if (m <= 2) y = y - 1
            era = int((y >= 0 ? y : y - 399) / 400)
            yoe = y - era * 400
            if (m > 2) m = m - 3
            else m = m + 9
            doy = int((153 * m + 2) / 5) + d - 1
            doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
            return era * 146097 + doe - 719468
        }
        function iso_epoch(ts,    y, mo, d, h, mi, se) {
            if (length(ts) < 19) return -1
            if (substr(ts, 5, 1) != "-" || substr(ts, 8, 1) != "-" || substr(ts, 11, 1) != "T" || substr(ts, 14, 1) != ":" || substr(ts, 17, 1) != ":") return -1
            y = substr(ts, 1, 4) + 0
            mo = substr(ts, 6, 2) + 0
            d = substr(ts, 9, 2) + 0
            h = substr(ts, 12, 2) + 0
            mi = substr(ts, 15, 2) + 0
            se = substr(ts, 18, 2) + 0
            if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || se > 60) return -1
            return days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + se
        }
        BEGIN {
            sr = ""; sr_ep = -1; sr_seq = 0
            tn = ""; tn_ep = -1; tn_seq = 0
            seq = 0
        }
        {
            seq++
            if (index($0, "psiphon-run: starting ") > 0) {
                sr = ""; sr_ep = -1; sr_seq = 0
                tn = ""; tn_ep = -1; tn_seq = 0
                next
            }
            is_sr = (index($0, "\"noticeType\":\"ConnectedServerRegion\"") > 0)
            is_tn = (index($0, "\"noticeType\":\"Tunnels\"") > 0)
            if (!is_sr && !is_tn) next
            if (!match($0, /"timestamp":"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/)) next
            ts = substr($0, RSTART + 13, RLENGTH - 13)
            ep = iso_epoch(ts)
            if (ep < min_ep || ep > max_ep) next
            if (is_sr) {
                if (match($0, /"serverRegion":"[A-Z][A-Z]"/)) {
                    val = substr($0, RSTART + 16, 2)
                    if (ep >= sr_ep) {
                        sr = val
                        sr_ep = ep
                        sr_seq = seq
                    }
                }
            } else if (is_tn) {
                if (match($0, /"count":[0-9]+/)) {
                    val = substr($0, RSTART + 8, RLENGTH - 8)
                    if (ep >= tn_ep) {
                        tn = val
                        tn_ep = ep
                        tn_seq = seq
                    }
                    if (val == "0" && (ep > sr_ep || (ep == sr_ep && seq > sr_seq))) {
                        sr = ""
                        sr_ep = -1
                        sr_seq = 0
                    }
                }
            }
        }
        END {
            if (tn == "0" && (tn_ep > sr_ep || (tn_ep == sr_ep && tn_seq > sr_seq))) {
                sr = ""
            }
            if (sr == "" && tn == "") exit 1
            printf "%s\n%s\n", sr, tn
        }
    ' "$@" 2>/dev/null) || return 1
    _npcl_sr=$(printf '%s\n' "$_npcl_out" | sed -n '1p')
    _npcl_tn=$(printf '%s\n' "$_npcl_out" | sed -n '2p')
    case "$_npcl_sr" in
        [A-Z][A-Z]) NOTICE_SERVER_REGION=$_npcl_sr ;;
        *) NOTICE_SERVER_REGION="" ;;
    esac
    case "$_npcl_tn" in
        0|[1-9]*)
            case "$_npcl_tn" in
                *[!0-9]*) NOTICE_ACTIVE_TUNNELS="" ;;
                *) NOTICE_ACTIVE_TUNNELS=$_npcl_tn ;;
            esac
            ;;
        *) NOTICE_ACTIVE_TUNNELS="" ;;
    esac
    [ -n "$NOTICE_SERVER_REGION" ] || [ -n "$NOTICE_ACTIVE_TUNNELS" ] || return 1
    return 0
}

# Parses AvailableEgressRegions notices from log files.
# When min_ep >= 0, resets on "psiphon-run: starting " and filters to [min_ep, max_ep].
# When min_ep < 0, returns the latest notice across the files (for CLI regions stale check).
# Usage: notices_parse_available_regions <min_ep> <max_ep> <file1> [file2 ...]
# Sets: NOTICE_REGIONS_EPOCH, NOTICE_REGIONS_LIST
notices_parse_available_regions() {
    NOTICE_REGIONS_EPOCH=""
    NOTICE_REGIONS_LIST=""
    _npar_min=$1
    _npar_max=$2
    shift 2
    [ "$#" -ge 1 ] || return 1
    _npar_out=$(LC_ALL=C awk -v min_ep="$_npar_min" -v max_ep="$_npar_max" '
        function days_from_civil(y, m, d,    era, yoe, doy, doe) {
            if (m <= 2) y = y - 1
            era = int((y >= 0 ? y : y - 399) / 400)
            yoe = y - era * 400
            if (m > 2) m = m - 3
            else m = m + 9
            doy = int((153 * m + 2) / 5) + d - 1
            doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
            return era * 146097 + doe - 719468
        }
        function iso_epoch(ts,    y, mo, d, h, mi, se) {
            if (length(ts) < 19) return -1
            if (substr(ts, 5, 1) != "-" || substr(ts, 8, 1) != "-" || substr(ts, 11, 1) != "T" || substr(ts, 14, 1) != ":" || substr(ts, 17, 1) != ":") return -1
            y = substr(ts, 1, 4) + 0
            mo = substr(ts, 6, 2) + 0
            d = substr(ts, 9, 2) + 0
            h = substr(ts, 12, 2) + 0
            mi = substr(ts, 15, 2) + 0
            se = substr(ts, 18, 2) + 0
            if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || se > 60) return -1
            return days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + se
        }
        BEGIN {
            best_epoch = -1
            best_regions = ""
        }
        {
            if (min_ep >= 0 && index($0, "psiphon-run: starting ") > 0) {
                best_epoch = -1
                best_regions = ""
                next
            }
            if (index($0, "\"noticeType\":\"AvailableEgressRegions\"") == 0) next
            if (!match($0, /"timestamp":"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/)) next
            ts = substr($0, RSTART + 13, RLENGTH - 13)
            ep = iso_epoch(ts)
            if (ep < 0) next
            if (min_ep >= 0 && (ep < min_ep || ep > max_ep)) next
            p = index($0, "\"regions\":[")
            if (p == 0) next
            rest = substr($0, p + 11)
            q = index(rest, "]")
            if (q == 0) next
            arr = substr(rest, 1, q - 1)
            codes = ""
            count = 0
            while (match(arr, /"[A-Z][A-Z]"/)) {
                code = substr(arr, RSTART + 1, 2)
                if (count < 64) {
                    codes = (codes == "" ? code : codes " " code)
                    count++
                }
                arr = substr(arr, RSTART + RLENGTH)
            }
            if (count == 0) next
            if (ep >= best_epoch) {
                best_epoch = ep
                best_regions = codes
            }
        }
        END {
            if (best_epoch < 0) exit 1
            printf "%d\n%s\n", best_epoch, best_regions
        }
    ' "$@" 2>/dev/null) || return 1
    NOTICE_REGIONS_EPOCH=$(printf '%s\n' "$_npar_out" | sed -n '1p')
    NOTICE_REGIONS_LIST=$(printf '%s\n' "$_npar_out" | sed -n '2p')
    case "$NOTICE_REGIONS_EPOCH" in ''|*[!0-9]*) return 1 ;; esac
    [ -n "$NOTICE_REGIONS_LIST" ] || return 1
    return 0
}

# Parses whitelisted DPI diagnostic fields from client logs for the current
# client generation. Only counts/timings, transport protocol name, replay flag,
# fragmentor event count and a coarse error class are returned; raw diagnostic
# messages (which may include server/network details) are never exposed.
# Usage: notices_parse_dpi_logs <client_started_epoch> <max_epoch> <file...>
# Sets: NOTICE_DPI_TRANSPORT, NOTICE_DPI_IS_REPLAY, NOTICE_DPI_ESTABLISH_SEC,
#       NOTICE_DPI_ATTEMPTS, NOTICE_DPI_SUCCESSES, NOTICE_DPI_FAILURES,
#       NOTICE_DPI_RECONNECTS, NOTICE_DPI_FRAGMENTOR, NOTICE_DPI_LAST_ERROR
notices_parse_dpi_logs() {
    NOTICE_DPI_TRANSPORT=""
    NOTICE_DPI_IS_REPLAY=""
    NOTICE_DPI_ESTABLISH_SEC=""
    NOTICE_DPI_ATTEMPTS=""
    NOTICE_DPI_SUCCESSES=""
    NOTICE_DPI_FAILURES=""
    NOTICE_DPI_RECONNECTS=""
    NOTICE_DPI_FRAGMENTOR=""
    NOTICE_DPI_LAST_ERROR=""
    _npd_start=$1
    _npd_max=$2
    shift 2
    [ "$#" -ge 1 ] || return 1
    case "$_npd_start" in ''|*[!0-9]*) return 1 ;; esac
    case "$_npd_max" in ''|*[!0-9]*) return 1 ;; esac
    [ "$_npd_start" -gt 0 ] 2>/dev/null || return 1
    _npd_min=$((_npd_start - 2))
    _npd_out=$(LC_ALL=C awk -v min_ep="$_npd_min" -v max_ep="$_npd_max" -v start_ep="$_npd_start" '
        function days_from_civil(y, m, d,    era, yoe, doy, doe) {
            if (m <= 2) y = y - 1
            era = int((y >= 0 ? y : y - 399) / 400)
            yoe = y - era * 400
            if (m > 2) m = m - 3
            else m = m + 9
            doy = int((153 * m + 2) / 5) + d - 1
            doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
            return era * 146097 + doe - 719468
        }
        function iso_epoch(ts,    y, mo, d, h, mi, se) {
            if (length(ts) < 19) return -1
            if (substr(ts, 5, 1) != "-" || substr(ts, 8, 1) != "-" || substr(ts, 11, 1) != "T" || substr(ts, 14, 1) != ":" || substr(ts, 17, 1) != ":") return -1
            y = substr(ts, 1, 4) + 0
            mo = substr(ts, 6, 2) + 0
            d = substr(ts, 9, 2) + 0
            h = substr(ts, 12, 2) + 0
            mi = substr(ts, 15, 2) + 0
            se = substr(ts, 18, 2) + 0
            if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || se > 60) return -1
            return days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + se
        }
        function reset_all(    unused) {
            transport = ""
            isreplay = ""
            first_conn = -1
            attempts = 0
            successes = 0
            failures = 0
            starts = 0
            frag = 0
            errclass = ""
        }
        function classify(line, low) {
            low = tolower(line)
            if (low ~ /deadline exceeded|timed out|timeout/) return "timeout"
            if (low ~ /connection refused/) return "refused"
            if (low ~ /connection reset|reset by peer|broken pipe/) return "reset"
            if (low ~ /unexpected eof|eof/) return "eof"
            if (low ~ /no such host|server misbehaving|dns|resolv/) return "dns"
            if (low ~ /x509|certificate|tls:|handshake failure/) return "tls"
            if (low ~ /network is unreachable|no route to host/) return "network"
            if (low ~ /context canceled|context deadline/) return "canceled"
            return "other"
        }
        function take_protocol(line,    p) {
            if (match(line, /"protocol":"[A-Za-z0-9_-]+"/)) {
                p = substr(line, RSTART + 12, RLENGTH - 13)
                if (p ~ /^[A-Za-z0-9_-]+$/) transport = p
            }
        }
        BEGIN { reset_all() }
        {
            if (index($0, "psiphon-run: starting ") > 0) {
                reset_all()
                next
            }
            is_conn = (index($0, "\"noticeType\":\"ConnectingServer\"") > 0)
            is_connected = (index($0, "\"noticeType\":\"ConnectedServer\"") > 0)
            is_active = (index($0, "\"noticeType\":\"ActiveTunnel\"") > 0)
            is_frag = (index($0, "\"noticeType\":\"Fragmentor\"") > 0)
            is_warn = (index($0, "\"noticeType\":\"Warning\"") > 0)
            is_err = (index($0, "\"noticeType\":\"Error\"") > 0)
            is_info = (index($0, "\"noticeType\":\"Info\"") > 0)
            if (!is_conn && !is_connected && !is_active && !is_frag && !is_warn && !is_err && !is_info) next
            if (!match($0, /"timestamp":"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/)) next
            ts = substr($0, RSTART + 13, RLENGTH - 13)
            ep = iso_epoch(ts)
            if (ep < 0 || ep < min_ep || ep > max_ep) next
            if (is_conn) {
                attempts++
            } else if (is_connected) {
                successes++
                if (first_conn < 0 || ep < first_conn) first_conn = ep
                take_protocol($0)
                if (index($0, "\"isReplay\":true") > 0) isreplay = "true"
                else if (index($0, "\"isReplay\":false") > 0) isreplay = "false"
            } else if (is_active) {
                if (transport == "") take_protocol($0)
            } else if (is_frag) {
                frag++
            } else if (is_info || is_warn || is_err) {
                if (index($0, "failed to connect to ") > 0 || index($0, "failed to activate ") > 0) {
                    failures++
                    errclass = classify($0)
                } else if (is_info && index($0, "\"message\":\"start establishing\"") > 0) {
                    starts++
                }
            }
        }
        END {
            est = -1
            if (first_conn >= 0) {
                est = first_conn - start_ep
                if (est < 0) est = 0
            }
            reconnects = (starts > 0 ? starts - 1 : 0)
            if (failures == 0) errclass = "none"
            else if (errclass == "") errclass = "other"
            if (transport == "") transport = "-"
            if (isreplay == "") isreplay = "-"
            printf "%s\n%s\n%d\n%d\n%d\n%d\n%d\n%d\n%s\n", \
                transport, isreplay, est, attempts, successes, failures, reconnects, frag, errclass
        }
    ' "$@" 2>/dev/null) || return 1
    _npd_l1=$(printf '%s\n' "$_npd_out" | sed -n '1p')
    _npd_l2=$(printf '%s\n' "$_npd_out" | sed -n '2p')
    _npd_l3=$(printf '%s\n' "$_npd_out" | sed -n '3p')
    _npd_l4=$(printf '%s\n' "$_npd_out" | sed -n '4p')
    _npd_l5=$(printf '%s\n' "$_npd_out" | sed -n '5p')
    _npd_l6=$(printf '%s\n' "$_npd_out" | sed -n '6p')
    _npd_l7=$(printf '%s\n' "$_npd_out" | sed -n '7p')
    _npd_l8=$(printf '%s\n' "$_npd_out" | sed -n '8p')
    _npd_l9=$(printf '%s\n' "$_npd_out" | sed -n '9p')
    [ "$_npd_l1" = "-" ] || NOTICE_DPI_TRANSPORT=$_npd_l1
    [ "$_npd_l2" = "-" ] || NOTICE_DPI_IS_REPLAY=$_npd_l2
    if [ "$_npd_l3" != "-1" ]; then
        case "$_npd_l3" in ''|*[!0-9]*) ;; *) NOTICE_DPI_ESTABLISH_SEC=$_npd_l3 ;; esac
    fi
    for _npd_pair in \
        "attempts:$_npd_l4" "successes:$_npd_l5" "failures:$_npd_l6" \
        "reconnects:$_npd_l7" "fragmentor:$_npd_l8"; do
        _npd_k=${_npd_pair%%:*}
        _npd_v=${_npd_pair#*:}
        case "$_npd_v" in
            ''|*[!0-9]*) _npd_v=0 ;;
        esac
        case "$_npd_k" in
            attempts) NOTICE_DPI_ATTEMPTS=$_npd_v ;;
            successes) NOTICE_DPI_SUCCESSES=$_npd_v ;;
            failures) NOTICE_DPI_FAILURES=$_npd_v ;;
            reconnects) NOTICE_DPI_RECONNECTS=$_npd_v ;;
            fragmentor) NOTICE_DPI_FRAGMENTOR=$_npd_v ;;
        esac
    done
    case "$_npd_l9" in
        timeout|refused|reset|eof|dns|tls|network|canceled|other|none)
            NOTICE_DPI_LAST_ERROR=$_npd_l9 ;;
        *) NOTICE_DPI_LAST_ERROR="other" ;;
    esac
    return 0
}
