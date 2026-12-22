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

WORK_DIR=""
STAGE_DIR=""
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
    link_one "$SBIN_DIR/psiphon-tunnel-core" "$_ll_base/sbin/psiphon-tunnel-core" || return 1
    link_one "$INIT_DEST" "$_ll_base/etc/init.d/S99psiphon" || return 1
    link_one "$TEMPLATE_LINK" "$_ll_base/etc/psiphon/psiphon.config.in" || return 1
    return 0
}

valid_installed_version_dir() {
    _vvd_ver=$1
    case "$_vvd_ver" in ''|*[!0-9A-Za-z._-]*) return 1 ;; esac
    [ -d "$LIB_DIR/$_vvd_ver" ] || return 1
    [ -f "$LIB_DIR/$_vvd_ver/manifest" ] || return 1
    [ -f "$LIB_DIR/$_vvd_ver/bin/psiphon" ] || return 1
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

write_transaction() {
    mkdir -p "$LIB_DIR" 2>/dev/null || return 1
    _wt_tmp="$TRANSACTION_FILE.tmp.$$"
    {
        printf 'version=1\n'
        printf 'op=%s\n' "$TXN_OP"
        printf 'phase=%s\n' "$TXN_PHASE"
        printf 'from=%s\n' "$TXN_FROM"
        printf 'to=%s\n' "$TXN_TO"
        printf 'backup=%s\n' "$TXN_BACKUP"
        printf 'was_running=%s\n' "$TXN_WAS_RUNNING"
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
    curl -fsSL --connect-timeout 15 --max-time 300 \
        --retry 3 --retry-delay 2 --retry-connrefused \
        "$_fut_url" -o "$_fut_dest" < /dev/null &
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
        "$INIT_DEST" stop </dev/null >/dev/null 2>&1 || true
    fi
    stop_tracked_pid_minimal "$SUP_PID_FILE" "psiphon-supervisor" ""
    stop_tracked_pid_minimal "$CLIENT_PID_FILE" "psiphon-tunnel-core" "psiphon-run"
    rm -f "$RUN_DIR/rotate.request" 2>/dev/null || true
    return 0
}

start_service_minimal() {
    [ -x "$INIT_DEST" ] || return 1
    if ! "$INIT_DEST" start </dev/null >/dev/null 2>&1; then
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
                    _rt_restarted=1
                fi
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
HAVE_REGION=0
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
  --region CC|auto   exit country (two letters, or auto/empty)
  --socks-port N     loopback SOCKS5 port (default 10810)
  --http-port N      enable loopback HTTP proxy on port N
  --no-watchdog      disable the watchdog (WATCHDOG_ENABLED=0)
  --version X        install package version X (default: latest release)
  --update           update an existing install (no prompts, no config flags)
  --force            reinstall/update even when already at target version
  --help             show this help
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

# --- Argument parsing -------------------------------------------------------

while [ "$#" -gt 0 ]; do
    case "$1" in
        --region)
            [ "$#" -ge 2 ] || usage_error "option --region requires an argument"
            normalize_region "$2" || usage_error "invalid region: $2 (expected two letters or auto)"
            REGION_FLAG="$REGION_OUT"
            HAVE_REGION=1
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

if [ "$UPDATE" = 1 ]; then
    if [ "$HAVE_REGION" = 1 ] || [ "$HAVE_SOCKS" = 1 ] || [ "$HAVE_HTTP" = 1 ] || [ "$HAVE_WATCHDOG" = 1 ]; then
        usage_error "--update cannot be combined with --region/--socks-port/--http-port/--no-watchdog"
    fi
fi

# Data-only reader for the handful of port keys used before any modification.
read_existing_ports() {
    EX_SOCKS_PORT=""
    EX_HTTP_ENABLED=""
    EX_HTTP_PORT=""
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
            *) ;;
        esac
    done < "$SETTINGS"
    return 0
}

if [ -e "$SETTINGS" ]; then
    HAS_EXISTING_SETTINGS=1
fi
read_existing_ports 2>/dev/null || true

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

if command -v opkg >/dev/null 2>&1; then
    OPKG_BIN="$(command -v opkg)"
elif [ -x "$PREFIX/bin/opkg" ]; then
    OPKG_BIN="$PREFIX/bin/opkg"
elif [ -f "$PREFIX/bin/opkg" ]; then
    OPKG_BIN="$PREFIX/bin/opkg"
else
    die "opkg not found (looked in PATH and $PREFIX/bin); is Entware installed?"
fi

have_ca_bundle() {
    [ -r "$PREFIX/etc/ssl/certs/ca-certificates.crt" ] || \
        [ -r "/etc/ssl/certs/ca-certificates.crt" ]
}

if ! command -v curl >/dev/null 2>&1 || ! have_ca_bundle; then
    if [ -n "$OPKG_BIN" ]; then
        "$OPKG_BIN" update </dev/null >/dev/null 2>&1 || true
        "$OPKG_BIN" install curl ca-certificates </dev/null >/dev/null 2>&1 || true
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
            if [ -n "$_opkg_file" ]; then
                _endian="$(od -An -tu1 -j5 -N1 "$_opkg_file" 2>/dev/null | tr -d ' \t\r\n')"
                _endian="$(printf '%s' "$_endian" | sed 's/^0*//')"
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
    printf '%s' "$1" >&4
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

# --- Listener check for a fresh install without an existing pointer ---------

port_listener_any() {
    _pal_port=$1
    _pal_hex="$(printf '%04X' "$_pal_port" 2>/dev/null)" || return 2
    _pal_any=0
    _pal_busy=0
    for _pal_file in "$NET_TCP_FILE" "$NET_TCP6_FILE"; do
        [ -r "$_pal_file" ] || continue
        _pal_any=1
        _pal_hit="$(awk -v p="$_pal_hex" '
            NR > 1 {
                split($2, a, ":")
                if (toupper(a[2]) == p && toupper($4) == "0A") { print "1"; exit }
            }
        ' "$_pal_file" 2>/dev/null || true)"
        if [ "$_pal_hit" = "1" ]; then
            _pal_busy=1
            break
        fi
    done
    if [ "$_pal_any" = 0 ]; then
        return 2
    fi
    if [ "$_pal_busy" = 1 ]; then
        return 0
    fi
    return 1
}

if [ -z "$OLD_VER" ] && [ "$UPDATE" != 1 ]; then
    _lc_socks="$RES_SOCKS"
    _lc_http_enabled="$RES_HTTP_ENABLED"
    _lc_http_port="$RES_HTTP_PORT"
    if [ "$HAS_EXISTING_SETTINGS" = 1 ]; then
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
    _lc_warned=0
    _lc_check_port="$_lc_socks"
    _lc_more=1
    while [ "$_lc_more" = 1 ]; do
        _lc_more=0
        _lc_rc=0
        port_listener_any "$_lc_check_port" || _lc_rc=$?
        if [ "$_lc_rc" = 0 ]; then
            die "port $_lc_check_port is already in use by a listening process; choose another port"
        elif [ "$_lc_rc" = 2 ]; then
            if [ "$_lc_warned" = 0 ]; then
                printf 'install.sh: warning: cannot check listening ports (neither %s nor %s is readable)\n' \
                    "$NET_TCP_FILE" "$NET_TCP6_FILE" >&2
                _lc_warned=1
            fi
        fi
        if [ "$_lc_http_enabled" = 1 ] && [ "$_lc_check_port" = "$_lc_socks" ]; then
            _lc_check_port="$_lc_http_port"
            _lc_more=1
        fi
    done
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
            if (name == want) { print tolower(hash); exit }
        }
    ' "$_se_file" 2>/dev/null
}

ARCHIVE_NAME="psiphon-keenetic-${TARGET_VERSION}-${ARCH}.tar.gz"
ASSET_BASE="$RELEASE_BASE_URL/download/v${TARGET_VERSION}"

download_file "$ASSET_BASE/SHA256SUMS" "$WORK_DIR/SHA256SUMS" || exit 1
download_file "$ASSET_BASE/$ARCHIVE_NAME" "$WORK_DIR/$ARCHIVE_NAME" || exit 1

_expected="$(sha256_expected "$WORK_DIR/SHA256SUMS" "$ARCHIVE_NAME" || true)"
if [ -z "$_expected" ]; then
    die "SHA256SUMS has no valid entry for $ARCHIVE_NAME"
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

# Validate archive members before extraction: only regular files/directories
# under the expected single top-level directory, no absolute paths, no '..',
# no symlinks or hardlinks (prevents writes outside the staging directory).
if ! tar -tzf "$WORK_DIR/$ARCHIVE_NAME" > "$WORK_DIR/archive.list" </dev/null 2>/dev/null; then
    die "failed to list archive $ARCHIVE_NAME"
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
if ! tar -tvf "$WORK_DIR/$ARCHIVE_NAME" > "$WORK_DIR/archive.verbose" </dev/null 2>/dev/null; then
    die "failed to inspect archive $ARCHIVE_NAME"
fi
while IFS= read -r _ar_vline || [ -n "$_ar_vline" ]; do
    _ar_vline="${_ar_vline%"$CR"}"
    [ -n "$_ar_vline" ] || continue
    case "$_ar_vline" in
        -*|d*) ;;
        *)
            die "unsafe archive member type in $ARCHIVE_NAME: $(printf '%s' "$_ar_vline" | cut -c1-80)"
            ;;
    esac
done < "$WORK_DIR/archive.verbose"

mkdir -p "$LIB_DIR" 2>/dev/null || die "cannot create $LIB_DIR"
ensure_stage_dir || die "cannot create staging directory under $LIB_DIR"

if ! tar -xzf "$WORK_DIR/$ARCHIVE_NAME" -C "$STAGE_DIR" </dev/null 2>/dev/null; then
    die "failed to extract $ARCHIVE_NAME"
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
    sbin/psiphon-run \
    sbin/psiphon-supervisor \
    sbin/psiphon-watchdog \
    sbin/psiphon-watchdogd \
    sbin/psiphon-tunnel-core \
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
    etc/init.d/S99psiphon
do
    if [ ! -x "$NEW_ROOT/$_rel" ]; then
        die "invalid archive: $_rel is not executable"
    fi
done

_mf_format=""
_mf_pkg=""
_mf_arch=""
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

# --- Service verification and rollback helpers ------------------------------

service_viable() {
    pid_record_read "$SUP_PID_FILE" || return 1
    _sv_sup=$REC_PID
    cmd_matches_name "$_sv_sup" "psiphon-supervisor" || return 1
    pid_record_read "$CLIENT_PID_FILE" || return 1
    _sv_cli=$REC_PID
    if ! cmd_matches_name "$_sv_cli" "psiphon-tunnel-core" && \
       ! cmd_matches_name "$_sv_cli" "psiphon-run"; then
        return 1
    fi
    [ -r "$STATE_FILE" ] || return 1
    _sv_state="$(sed -n 's/^state=//p' "$STATE_FILE" 2>/dev/null | head -n 1 | tr -d '\r')"
    [ "$_sv_state" = "running" ] || return 1
    _sv_last_exit="$(sed -n 's/^last_exit=//p' "$STATE_FILE" 2>/dev/null | head -n 1 | tr -d '\r')"
    [ -z "$_sv_last_exit" ] || return 1
    return 0
}

verify_service() {
    # Require three consecutive viable samples one second apart. A binary that
    # exits shortly after launch (broken release or slow wrapper crash) must
    # not pass verification because the first sample happened before exit.
    _vs_try=0
    _vs_ok=0
    while [ "$_vs_try" -lt 8 ]; do
        sleep 1 &
        wait $! 2>/dev/null || true
        _vs_try=$((_vs_try + 1))
        if service_viable; then
            _vs_ok=$((_vs_ok + 1))
            if [ "$_vs_ok" -ge 3 ]; then
                return 0
            fi
        else
            _vs_ok=0
        fi
    done
    return 1
}

fresh_cleanup_after_failure() {
    rm -f "$CURRENT_FILE" 2>/dev/null || true
    rm -f "$BIN_DIR/psiphon" \
        "$SBIN_DIR/psiphon-run" \
        "$SBIN_DIR/psiphon-supervisor" \
        "$SBIN_DIR/psiphon-watchdog" \
        "$SBIN_DIR/psiphon-watchdogd" \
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
        if start_service_minimal && verify_service; then
            :
        else
            _rb_ok=0
        fi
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

if [ -x "$INIT_DEST" ] && pid_record_read "$SUP_PID_FILE" && \
   cmd_matches_name "$REC_PID" "psiphon-supervisor"; then
    WAS_RUNNING=1
else
    WAS_RUNNING=0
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
TXN_SETTINGS_EXISTED=0
[ "$HAS_EXISTING_SETTINGS" = 1 ] && TXN_SETTINGS_EXISTED=1
TXN_DATA_EXISTED=$DATA_DIR_EXISTED
TXN_SETTINGS_SNAPSHOT=0
if [ "$HAS_EXISTING_SETTINGS" = 1 ] && [ "$UPDATE" = 0 ]; then
    if [ "$HAVE_REGION" = 1 ] || [ "$HAVE_SOCKS" = 1 ] || [ "$HAVE_HTTP" = 1 ] || [ "$HAVE_WATCHDOG" = 1 ]; then
        if ! save_settings_snapshot; then
            die "cannot snapshot existing settings to $SETTINGS_SNAPSHOT_FILE"
        fi
        TXN_SETTINGS_SNAPSHOT=1
    fi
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

if [ "$WAS_RUNNING" = 1 ] || [ -x "$INIT_DEST" ]; then
    if [ -x "$INIT_DEST" ]; then
        "$INIT_DEST" stop </dev/null >/dev/null 2>&1 || true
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
    _ss_tmp="$SETTINGS.tmp.$$"
    if [ -r "$SETTINGS" ]; then
        if ! awk -v k="$_ss_key" -v v="$_ss_val" '
            BEGIN { done = 0 }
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

mkdir -p "$SETTINGS_DIR" 2>/dev/null || _activate_failed "cannot create $SETTINGS_DIR"

if [ "$HAS_EXISTING_SETTINGS" = 0 ] && [ "$UPDATE" = 0 ]; then
    cp "$NEW_ROOT/etc/psiphon/settings.conf" "$SETTINGS" 2>/dev/null || _activate_failed "cannot install settings.conf"
    chmod 600 "$SETTINGS" 2>/dev/null || _activate_failed "cannot chmod settings.conf"
    set_setting EGRESS_REGION "\"$RES_REGION\"" || _activate_failed "cannot write EGRESS_REGION"
    set_setting SOCKS_PORT "$RES_SOCKS" || _activate_failed "cannot write SOCKS_PORT"
    set_setting HTTP_ENABLED "$RES_HTTP_ENABLED" || _activate_failed "cannot write HTTP_ENABLED"
    set_setting HTTP_PORT "$RES_HTTP_PORT" || _activate_failed "cannot write HTTP_PORT"
    set_setting WATCHDOG_ENABLED "$RES_WATCHDOG" || _activate_failed "cannot write WATCHDOG_ENABLED"
elif [ "$HAS_EXISTING_SETTINGS" = 1 ] && [ "$UPDATE" != 1 ]; then
    if [ "$HAVE_REGION" = 1 ]; then
        set_setting EGRESS_REGION "\"$REGION_FLAG\"" || _activate_failed "cannot write EGRESS_REGION"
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
if ! "$INIT_DEST" start </dev/null >/dev/null 2>&1; then
    _activate_failed "service failed to start with psiphon-keenetic $TARGET_VERSION"
fi
if ! verify_service; then
    _activate_failed "service did not become viable with psiphon-keenetic $TARGET_VERSION"
fi
if [ "$SHOULD_START" != 1 ]; then
    # The service was stopped before the update. It was started briefly only
    # to verify the new version; return it to the original stopped state.
    "$INIT_DEST" stop </dev/null >/dev/null 2>&1 || true
    if pid_record_read "$SUP_PID_FILE" && \
       cmd_matches_name "$REC_PID" "psiphon-supervisor"; then
        stop_tracked_pid_minimal "$SUP_PID_FILE" "psiphon-supervisor" ""
    fi
    if pid_record_read "$CLIENT_PID_FILE"; then
        stop_tracked_pid_minimal "$CLIENT_PID_FILE" "psiphon-tunnel-core" "psiphon-run"
    fi
fi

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
