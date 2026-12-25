#!/bin/sh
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
