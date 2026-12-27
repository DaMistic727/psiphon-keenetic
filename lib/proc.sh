#!/bin/sh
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
