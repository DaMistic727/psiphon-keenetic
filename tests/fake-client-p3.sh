#!/bin/sh
# Phase 3 fake psiphon-tunnel-core: stays alive, binds/registers a loopback
# LISTEN socket for its configured SOCKS (and optional HTTP) port so service
# readiness checks verify real listener ownership, exits promptly on SIGTERM,
# and records every invocation under $P3_MOCK_CONF/core.log when configured.
# shellcheck disable=SC2329  # trap handler is invoked by signal

# Resolve versioned script directory even when invoked through /opt/sbin symlink.
_fc_self=$0
_fc_hops=0
while [ -L "$_fc_self" ] && [ "$_fc_hops" -lt 10 ]; do
    _fc_link=$(readlink "$_fc_self" 2>/dev/null || true)
    [ -n "$_fc_link" ] || break
    case "$_fc_link" in
        /*) _fc_self=$_fc_link ;;
        *) _fc_self="${_fc_self%/*}/$_fc_link" ;;
    esac
    _fc_hops=$((_fc_hops + 1))
done
_fc_dir=${_fc_self%/*}
if [ -r "$_fc_dir/.start-delay" ]; then
    IFS= read -r _fc_delay < "$_fc_dir/.start-delay" || _fc_delay=""
    case "$_fc_delay" in ''|*[!0-9]*) ;; *) sleep "$_fc_delay" ;; esac
fi
if [ -r "$_fc_dir/.socks5-mode" ]; then
    IFS= read -r _fc_mode < "$_fc_dir/.socks5-mode" || _fc_mode=""
    if [ -n "$_fc_mode" ]; then
        PSIPHON_FAKE_SOCKS5_MODE=$_fc_mode
        export PSIPHON_FAKE_SOCKS5_MODE
    fi
fi

_fc_bound_ino=""
if [ "${1:-}" = "--fake-bound" ] && [ "$#" -ge 2 ]; then
    _fc_bound_ino=$2
    shift 2
fi

if [ -z "$_fc_bound_ino" ] && [ -n "${P3_MOCK_CONF:-}" ]; then
    mkdir -p "$P3_MOCK_CONF" 2>/dev/null || true
    printf 'invoked args=%s\n' "$*" >> "$P3_MOCK_CONF/core.log" 2>/dev/null || true
fi

_fc_cfg=""
_fc_prev=""
for _fc_arg in "$@"; do
    if [ "$_fc_prev" = "-config" ]; then
        _fc_cfg=$_fc_arg
        break
    fi
    _fc_prev=$_fc_arg
done

_fc_socks=""
_fc_http=""
if [ -n "$_fc_cfg" ] && [ -r "$_fc_cfg" ]; then
    _fc_socks="$(awk -F: '/"LocalSocksProxyPort"[[:space:]]*:/ { gsub(/[^0-9]/, "", $2); print $2; exit }' "$_fc_cfg" 2>/dev/null || true)"
    _fc_http_dis="$(awk -F: '/"DisableLocalHTTPProxy"[[:space:]]*:/ { gsub(/[^a-z]/, "", $2); print $2; exit }' "$_fc_cfg" 2>/dev/null || true)"
    if [ "$_fc_http_dis" = "false" ]; then
        _fc_http="$(awk -F: '/"LocalHttpProxyPort"[[:space:]]*:/ { gsub(/[^0-9]/, "", $2); print $2; exit }' "$_fc_cfg" 2>/dev/null || true)"
    fi
fi

# On Linux (where /proc/<pid>/fd exists) with python3 available, open a real
# inheritable loopback listening TCP socket and re-exec /bin/sh with the same
# PID and argv[1]=script path so cmd_matches_name AND own_client_owns_inode
# both verify real kernel socket ownership.
if [ "${PSIPHON_FAKE_NO_LISTEN:-0}" != "1" ] && [ -z "$_fc_bound_ino" ] && [ -n "$_fc_socks" ]; then
    if [ -d /proc/self/fd ] && command -v python3 >/dev/null 2>&1; then
        exec python3 -c '
import os, socket, sys, time

script = sys.argv[1]
socks_port = int(sys.argv[2])
http_port = int(sys.argv[3]) if sys.argv[3] else 0
orig_args = sys.argv[4:]
tcp_file = os.environ.get("PSIPHON_NET_TCP_FILE", "")
use_mock_table = bool(tcp_file and tcp_file != "/proc/net/tcp")
serve_socks = os.environ.get("PSIPHON_FAKE_SOCKS5", "1") == "1"
serve_mode = os.environ.get("PSIPHON_FAKE_SOCKS5_MODE", "ok")

s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
bind_port = socks_port if serve_socks else (0 if use_mock_table else socks_port)
s.bind(("127.0.0.1", bind_port))
s.listen(8)
fd = s.fileno()
os.set_inheritable(fd, True)
ino = os.fstat(fd).st_ino

if use_mock_table:
    lines = []
    for p in ([socks_port] + ([http_port] if http_port > 0 else [])):
        lines.append(
            f"  99: 0100007F:{p:04X} 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 {ino}\n"
        )
    if not os.path.exists(tcp_file):
        with open(tcp_file, "w") as f:
            f.write("  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n")
    with open(tcp_file, "a") as f:
        for ln in lines:
            f.write(ln)

if serve_socks:
    child = os.fork()
    if child == 0:
        ppid = os.getppid()
        s.settimeout(0.05)
        while True:
            try:
                os.kill(ppid, 0)
            except OSError:
                break
            try:
                conn, _ = s.accept()
            except socket.timeout:
                continue
            except Exception:
                break
            try:
                conn.settimeout(1)
                data = conn.recv(3)
                if serve_mode == "hang":
                    time.sleep(3)
                elif serve_mode == "http":
                    conn.sendall(b"HTTP/1.1 400 Bad Request\r\n\r\n")
                elif serve_mode == "eof":
                    pass
                elif serve_mode == "short":
                    conn.sendall(b"\x05")
                elif serve_mode == "badversion":
                    conn.sendall(b"\x04\x00")
                elif serve_mode == "unsupported":
                    conn.sendall(b"\x05\x02")
                elif data == b"\x05\x01\x00":
                    conn.sendall(b"\x05\x00")
                    try:
                        conn.recv(1)
                    except Exception:
                        pass
            except Exception:
                pass
            finally:
                try:
                    conn.close()
                except Exception:
                    pass
        os._exit(0)

os.execv("/bin/sh", ["/bin/sh", script, "--fake-bound", str(ino)] + orig_args)
' "$0" "$_fc_socks" "${_fc_http:-}" "$@"
    elif [ -n "${PSIPHON_NET_TCP_FILE:-}" ] && [ "$PSIPHON_NET_TCP_FILE" != "/proc/net/tcp" ]; then
        _fc_socks_pid=""
        if [ "${PSIPHON_FAKE_NO_LISTEN:-0}" != "1" ] && \
           [ "${PSIPHON_FAKE_SOCKS5:-1}" = "1" ] && command -v python3 >/dev/null 2>&1; then
            python3 -c '
import os, socket, sys, time
port = int(sys.argv[1])
ppid = int(sys.argv[2])
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(8)
s.settimeout(0.25)
serve_mode = os.environ.get("PSIPHON_FAKE_SOCKS5_MODE", "ok")
while True:
    try:
        os.kill(ppid, 0)
    except OSError:
        break
    try:
        conn, _ = s.accept()
    except socket.timeout:
        continue
    except Exception:
        break
    try:
        conn.settimeout(1)
        data = conn.recv(3)
        if serve_mode == "hang":
            time.sleep(3)
        elif serve_mode == "http":
            conn.sendall(b"HTTP/1.1 400 Bad Request\r\n\r\n")
        elif serve_mode == "eof":
            pass
        elif serve_mode == "short":
            conn.sendall(b"\x05")
        elif serve_mode == "badversion":
            conn.sendall(b"\x04\x00")
        elif serve_mode == "unsupported":
            conn.sendall(b"\x05\x02")
        elif data == b"\x05\x01\x00":
            conn.sendall(b"\x05\x00")
            try:
                conn.recv(1)
            except Exception:
                pass
    except Exception:
        pass
    finally:
        try:
            conn.close()
        except Exception:
            pass
' "$_fc_socks" "$$" >/dev/null 2>&1 &
            _fc_socks_pid=$!
        fi
        # Non-procfs fallback (e.g. macOS): register loopback LISTEN entries in mock net_tcp.
        _fc_bound_ino="${$}001"
        if [ ! -f "$PSIPHON_NET_TCP_FILE" ]; then
            printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n' \
                > "$PSIPHON_NET_TCP_FILE" 2>/dev/null || true
        fi
        _fc_shex="$(printf '%04X' "$_fc_socks" 2>/dev/null || true)"
        if [ -n "$_fc_shex" ]; then
            printf '  99: 0100007F:%s 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 %s\n' \
                "$_fc_shex" "$_fc_bound_ino" >> "$PSIPHON_NET_TCP_FILE" 2>/dev/null || true
        fi
        if [ -n "$_fc_http" ]; then
            _fc_hhex="$(printf '%04X' "$_fc_http" 2>/dev/null || true)"
            if [ -n "$_fc_hhex" ]; then
                printf '  99: 0100007F:%s 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 %s\n' \
                    "$_fc_hhex" "$_fc_bound_ino" >> "$PSIPHON_NET_TCP_FILE" 2>/dev/null || true
            fi
        fi
    fi
fi

_cleanup_mock_table() {
    if [ -n "$_fc_bound_ino" ] && [ -n "${PSIPHON_NET_TCP_FILE:-}" ] && \
       [ "$PSIPHON_NET_TCP_FILE" != "/proc/net/tcp" ] && [ -f "$PSIPHON_NET_TCP_FILE" ]; then
        _fc_tmp="${PSIPHON_NET_TCP_FILE}.rm.$$"
        if awk -v ino="$_fc_bound_ino" '$10 != ino { print }' "$PSIPHON_NET_TCP_FILE" > "$_fc_tmp" 2>/dev/null; then
            mv -f "$_fc_tmp" "$PSIPHON_NET_TCP_FILE" 2>/dev/null || rm -f "$_fc_tmp" 2>/dev/null || true
        else
            rm -f "$_fc_tmp" 2>/dev/null || true
        fi
    fi
}

_sleep_pid=""
on_term() {
    if [ -n "$_sleep_pid" ]; then
        kill "$_sleep_pid" 2>/dev/null || true
    fi
    if [ -n "${_fc_socks_pid:-}" ]; then
        kill "$_fc_socks_pid" 2>/dev/null || true
    fi
    _cleanup_mock_table
    exit 0
}

trap on_term TERM INT
trap '' HUP

while :; do
    sleep 60 &
    _sleep_pid=$!
    wait "$_sleep_pid" 2>/dev/null || true
    _sleep_pid=""
done
