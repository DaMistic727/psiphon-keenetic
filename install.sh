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

WORK_DIR="$TMPBASE/psiphon-install.$$"
STAGE_DIR="$LIB_DIR/.staging.$$"
OLD_BACKUP="$LIB_DIR/.old.$$"
# Set while the previous version dir still sits at the target path (before it
# is moved aside). Rollback must not delete it if the backup move failed.
TARGET_WAS_OLD=0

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
SETTINGS_SNAPSHOT=""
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

cleanup() {
    if [ -n "$WORK_DIR" ]; then
        rm -rf "$WORK_DIR" 2>/dev/null || true
    fi
    if [ -n "$STAGE_DIR" ]; then
        rm -rf "$STAGE_DIR" 2>/dev/null || true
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
}
trap cleanup 0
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
    mkdir -p "$WORK_DIR" 2>/dev/null || die "cannot create temp directory $WORK_DIR"
    if ! curl -fsSL "$RELEASE_BASE_URL/latest/download/VERSION" -o "$WORK_DIR/VERSION" < /dev/null; then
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

mkdir -p "$WORK_DIR" 2>/dev/null || die "cannot create temp directory $WORK_DIR"

download_file() {
    _df_url=$1
    _df_dest=$2
    if ! curl -fsSL "$_df_url" -o "$_df_dest" < /dev/null; then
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

mkdir -p "$LIB_DIR" 2>/dev/null || die "cannot create $LIB_DIR"
rm -rf "$STAGE_DIR" 2>/dev/null || true
mkdir -p "$STAGE_DIR" 2>/dev/null || die "cannot create staging directory $STAGE_DIR"

if ! tar -xzf "$WORK_DIR/$ARCHIVE_NAME" -C "$STAGE_DIR" </dev/null 2>/dev/null; then
    die "failed to extract $ARCHIVE_NAME"
fi

ARCHIVE_ROOT_NAME="psiphon-keenetic-${TARGET_VERSION}-${ARCH}"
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

cmd_matches() {
    _cm_pid=$1
    _cm_pat=$2
    case "$_cm_pid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    if [ -r "/proc/$_cm_pid/cmdline" ]; then
        tr '\0' ' ' < "/proc/$_cm_pid/cmdline" 2>/dev/null | grep -F "$_cm_pat" >/dev/null 2>&1
        return $?
    fi
    ps -o command= -p "$_cm_pid" 2>/dev/null | grep -F "$_cm_pat" >/dev/null 2>&1
}

service_viable() {
    read_pid "$SUP_PID_FILE" || return 1
    _sv_sup=$_rp
    pid_alive "$_sv_sup" || return 1
    cmd_matches "$_sv_sup" "$PREFIX/sbin/psiphon-supervisor" || return 1
    read_pid "$CLIENT_PID_FILE" || return 1
    _sv_cli=$_rp
    pid_alive "$_sv_cli" || return 1
    if ! cmd_matches "$_sv_cli" "$PREFIX/sbin/psiphon-tunnel-core"; then
        cmd_matches "$_sv_cli" "$PREFIX/sbin/psiphon-run" || return 1
    fi
    [ -r "$STATE_FILE" ] || return 1
    _sv_state="$(sed -n 's/^state=//p' "$STATE_FILE" 2>/dev/null | head -n 1 | tr -d '\r')"
    [ "$_sv_state" = "running" ] || return 1
    _sv_last_exit="$(sed -n 's/^last_exit=//p' "$STATE_FILE" 2>/dev/null | head -n 1 | tr -d '\r')"
    [ -z "$_sv_last_exit" ] || return 1
    return 0
}

verify_service() {
    sleep 1
    _vs_try=0
    while [ "$_vs_try" -lt 5 ]; do
        if service_viable; then
            return 0
        fi
        _vs_try=$((_vs_try + 1))
        if [ "$_vs_try" -lt 5 ]; then
            sleep 1
        fi
    done
    return 1
}

_activate_failed() {
    printf 'install.sh: %s\n' "$1" >&2
    if [ -x "$INIT_DEST" ]; then
        "$INIT_DEST" stop </dev/null >/dev/null 2>&1 || true
    fi
    if [ "$TARGET_WAS_OLD" = 0 ]; then
        rm -rf "${LIB_DIR:?}/${TARGET_VERSION:?}" 2>/dev/null || true
        if [ -d "$OLD_BACKUP" ]; then
            mv "$OLD_BACKUP" "${LIB_DIR:?}/${TARGET_VERSION:?}" 2>/dev/null || true
        fi
    fi
    if [ -n "$SETTINGS_SNAPSHOT" ] && [ -f "$SETTINGS_SNAPSHOT" ] && [ -e "$SETTINGS" ]; then
        cp "$SETTINGS_SNAPSHOT" "$SETTINGS" 2>/dev/null || true
        chmod 600 "$SETTINGS" 2>/dev/null || true
    fi

    if [ -n "$OLD_VER" ]; then
        _rb_ok=1
        write_current "$OLD_VER" || _rb_ok=0
        link_links_for "$OLD_VER" || _rb_ok=0
        _rb_started=0
        if [ "$_rb_ok" = 1 ] && [ -x "$INIT_DEST" ]; then
            if "$INIT_DEST" start </dev/null >/dev/null 2>&1; then
                if verify_service; then
                    _rb_started=1
                fi
            fi
        fi
        if [ "$_rb_ok" = 1 ] && [ "$_rb_started" = 1 ]; then
            echo "update failed; rolled back to $OLD_VER"
        else
            echo "update failed; rollback failed"
        fi
        exit 1
    fi

    # Fresh install failure: remove everything created by this run.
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
    rm -rf "$TMPBASE/psiphon" 2>/dev/null || true
    rm -rf "$WORK_DIR" "$STAGE_DIR" 2>/dev/null || true
    if [ "$PRE_TMPBASE" = 0 ]; then
        rmdir "$TMPBASE" 2>/dev/null || true
    fi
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
    exit 1
}

# --- Stable links and current-version pointer -------------------------------

write_current() {
    _wc_ver=$1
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

# --- Stop existing service, prepare settings/data ---------------------------

if [ -d "$DATA_DIR" ]; then
    DATA_DIR_EXISTED=1
fi

if [ -x "$INIT_DEST" ]; then
    "$INIT_DEST" stop </dev/null >/dev/null 2>&1 || true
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

# Snapshot pre-existing settings before a non-update reinstall applies explicit
# flags, so a failed activation can restore the previous state.
if [ "$HAS_EXISTING_SETTINGS" = 1 ] && [ "$UPDATE" = 0 ]; then
    if [ "$HAVE_REGION" = 1 ] || [ "$HAVE_SOCKS" = 1 ] || [ "$HAVE_HTTP" = 1 ] || [ "$HAVE_WATCHDOG" = 1 ]; then
        if cp "$SETTINGS" "$WORK_DIR/settings.prev" 2>/dev/null; then
            SETTINGS_SNAPSHOT="$WORK_DIR/settings.prev"
        fi
    fi
fi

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

if [ -d "$LIB_DIR/$TARGET_VERSION" ]; then
    TARGET_WAS_OLD=1
    rm -rf "$OLD_BACKUP" 2>/dev/null || true
    if ! mv "$LIB_DIR/$TARGET_VERSION" "$OLD_BACKUP" 2>/dev/null; then
        _activate_failed "cannot back up existing $LIB_DIR/$TARGET_VERSION"
    fi
    TARGET_WAS_OLD=0
fi

if ! mv "$NEW_ROOT" "$LIB_DIR/$TARGET_VERSION" 2>/dev/null; then
    _activate_failed "cannot install $LIB_DIR/$TARGET_VERSION"
fi
rm -rf "$STAGE_DIR" 2>/dev/null || true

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

# --- Success cleanup --------------------------------------------------------

rm -rf "$OLD_BACKUP" 2>/dev/null || true
rm -rf "$STAGE_DIR" 2>/dev/null || true
for _sd in "$LIB_DIR"/*; do
    [ -d "$_sd" ] || continue
    [ "$_sd" = "$LIB_DIR/$TARGET_VERSION" ] && continue
    rm -rf "$_sd" 2>/dev/null || true
done

if [ -n "$OLD_VER" ]; then
    echo "updated psiphon-keenetic $OLD_VER -> $TARGET_VERSION"
else
    echo "installed psiphon-keenetic $TARGET_VERSION ($ARCH)"
fi
exit 0
