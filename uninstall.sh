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
  --keep-config   keep only /opt/etc/psiphon/settings.conf and the Psiphon data directory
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

# Stop and, if needed, force-kill every matching process. Returns 1 if any
# matching PID survives all rounds.
kill_all_project_processes() {
    _ka_round=0
    while [ "$_ka_round" -lt 3 ]; do
        _ka_round=$((_ka_round + 1))
        _ka_pids="$(collect_project_pids)"
        [ -n "$_ka_pids" ] || return 0
        for _ka_pid in $_ka_pids; do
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
    [ -z "$_ka_pids" ]
}

confirm_uninstall() {
    [ "$YES" = 1 ] && return 0
    if ! ( : < /dev/tty > /dev/tty ) 2>/dev/null; then
        printf 'uninstall.sh: confirmation needs /dev/tty; re-run with --yes\n' >&2
        return 1
    fi
    exec 3</dev/tty 4>/dev/tty || return 1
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

confirm_uninstall || exit 1

trap 'ops_lock_release' 0
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
ops_lock_acquire "uninstall" || exit 1

# 1. Stop the service through the installed init script if it still exists,
#    then sweep any remaining project process (including untracked orphans).
if [ -x "$INIT_DEST" ]; then
    "$INIT_DEST" stop </dev/null >/dev/null 2>&1 || true
fi
kill_all_project_processes || true

# 2. Remove stable entrypoints and all project-owned data/state paths.
rm -f "$BIN_DIR/psiphon" \
    "$SBIN_DIR/psiphon-run" \
    "$SBIN_DIR/psiphon-supervisor" \
    "$SBIN_DIR/psiphon-watchdog" \
    "$SBIN_DIR/psiphon-watchdogd" \
    "$SBIN_DIR/psiphon-tunnel-core" \
    "$INIT_DEST" \
    "$TEMPLATE_LINK" \
    "$CONFIG_FILE" 2>/dev/null || true
rm -rf "$LIB_DIR" "$TMPBASE/psiphon" 2>/dev/null || true
remove_temp_leftovers

if [ "$KEEP_CONFIG" = 1 ]; then
    if [ -d "$SETTINGS_DIR" ]; then
        for _u_e in "$SETTINGS_DIR"/* "$SETTINGS_DIR"/.[!.]* "$SETTINGS_DIR"/..?*; do
            if [ -e "$_u_e" ] || [ -L "$_u_e" ]; then
                if [ "$_u_e" = "$SETTINGS" ] && [ -f "$SETTINGS" ] && [ ! -L "$SETTINGS" ]; then
                    continue
                fi
                rm -rf "$_u_e" 2>/dev/null || true
            fi
        done
    fi
    if [ -d "$VAR_DIR" ]; then
        for _u_e in "$VAR_DIR"/* "$VAR_DIR"/.[!.]* "$VAR_DIR"/..?*; do
            if [ -e "$_u_e" ] || [ -L "$_u_e" ]; then
                if [ "$_u_e" = "$DATA_DIR" ] && [ -d "$DATA_DIR" ] && [ ! -L "$DATA_DIR" ]; then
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
kill_all_project_processes || true
rm -rf "$TMPBASE/psiphon" 2>/dev/null || true
remove_temp_leftovers

_leftovers=""
for _lv_path in \
    "$BIN_DIR/psiphon" \
    "$SBIN_DIR/psiphon-run" \
    "$SBIN_DIR/psiphon-supervisor" \
    "$SBIN_DIR/psiphon-watchdog" \
    "$SBIN_DIR/psiphon-watchdogd" \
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
    printf 'psiphon-keenetic uninstalled (kept %s and %s)\n' "$SETTINGS" "$DATA_DIR"
else
    printf 'psiphon-keenetic uninstalled completely: no files, configs, logs or processes remain\n'
fi
exit 0
