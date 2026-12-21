#!/bin/sh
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

# List every live process that belongs to this installation. Matches both the
# stable /opt/sbin/psiphon-* entrypoints and versioned /opt/lib/psiphon/...
# paths, so orphaned watchdog/core/client processes are found even without
# PID files. Never matches the invoking shell or the CLI itself.
collect_project_pids() {
    if [ -d /proc ]; then
        for _cp_dir in /proc/[0-9]*; do
            [ -d "$_cp_dir" ] || continue
            _cp_pid=${_cp_dir#/proc/}
            case "$_cp_pid" in ''|*[!0-9]*) continue ;; esac
            [ "$_cp_pid" = "$$" ] && continue
            _cp_cmdline="$_cp_dir/cmdline"
            [ -r "$_cp_cmdline" ] || continue
            if tr '\0' ' ' < "$_cp_cmdline" 2>/dev/null | \
               grep -F -e "$PREFIX/sbin/psiphon-" -e "$PREFIX/lib/psiphon/" \
                   -e "$REAL_PREFIX/sbin/psiphon-" -e "$REAL_PREFIX/lib/psiphon/" >/dev/null 2>&1; then
                printf '%s\n' "$_cp_pid"
            fi
        done
    else
        ps -eo pid=,args= 2>/dev/null | while read -r _cp_pid _cp_args; do
            case "$_cp_pid" in ''|*[!0-9]*) continue ;; esac
            [ "$_cp_pid" = "$$" ] && continue
            case "$_cp_args" in
                *"$PREFIX/sbin/psiphon-"*|*"$PREFIX/lib/psiphon/"*|*"$REAL_PREFIX/sbin/psiphon-"*|*"$REAL_PREFIX/lib/psiphon/"*)
                    printf '%s\n' "$_cp_pid"
                    ;;
            esac
        done
    fi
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
