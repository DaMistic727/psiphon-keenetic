#!/bin/sh
# Test fixture psiphon-probe implementing the --version capability marker and
# the local RFC 1928 method-negotiation operation (--mode socks5 --kv).
# Production uses the static Go binary built from cmd/psiphon-probe; tests can
# substitute a real compiled binary via PSIPHON_TEST_PROBE_BIN.
# shellcheck disable=SC2016  # literal python source

_mode=""
_socks=""
_timeout="2"
_kv=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --version)
            printf 'psiphon-probe 0.4.3-test (uTLS+HTTP/2, SOCKS5-only, tls-h2-only, ops=socks5-check-v1)\n'
            exit 0
            ;;
        --mode)
            shift; _mode=${1:-}; ;;
        --socks)
            shift; _socks=${1:-}; ;;
        --timeout)
            shift; _timeout=${1:-2}; ;;
        --kv)
            _kv=1
            shift ;;
        --json|--profile|--deny|--server-region|--url|--expect-code|--expect-substr|--ca-cert)
            if [ "$1" = "--json" ]; then
                shift
            else
                shift 2 2>/dev/null || shift
            fi
            ;;
        --seek-gl-ru|--stalled-check|--rotate)
            shift ;;
        *)
            shift ;;
    esac
done

if [ "$_mode" != "socks5" ] && [ "$_mode" != "socks5-check" ]; then
    printf '%s\n' '{"ok":false,"verdict":"local-error","detail":"unknown-mode","exit_code":5}'
    exit 5
fi

if ! command -v python3 >/dev/null 2>&1; then
    printf 'verdict=local-error detail=socks5-helper-python-missing stage=helper reason=missing-python\n'
    exit 5
fi

exec python3 - "$_socks" "$_timeout" <<'PY'
import errno
import socket
import sys
import time

socks = sys.argv[1] if len(sys.argv) > 1 else ""
timeout = float(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 2.0
deadline = time.monotonic() + timeout
host = ""
port = 0


def emit(verdict, detail, stage, reason, code):
    dur = int((timeout - max(0.0, deadline - time.monotonic())) * 1000)
    print(
        f"verdict={verdict} detail={detail} stage={stage} reason={reason} "
        f"deadline_ms={int(timeout * 1000)} duration_ms={max(0, dur)}"
    )
    raise SystemExit(code)


try:
    host, port_s = socks.rsplit(":", 1)
    port = int(port_s)
    if host.startswith("[") and host.endswith("]"):
        host = host[1:-1]
    if host not in ("127.0.0.1", "::1", "localhost") or not (1 <= port <= 65535):
        emit("local-error", "socks5-invalid-address", "config", "invalid-address", 5)
except Exception:
    emit("local-error", "socks5-invalid-address", "config", "invalid-address", 5)

remaining = deadline - time.monotonic()
if remaining <= 0:
    emit("inconclusive", "socks5-connect-timeout", "connect", "timeout", 2)

try:
    conn = socket.create_connection((host, port), timeout=remaining)
except socket.timeout:
    emit("inconclusive", "socks5-connect-timeout", "connect", "timeout", 2)
except ConnectionRefusedError:
    emit("inconclusive", "socks5-connect-refused", "connect", "refused", 2)
except OSError as exc:
    if exc.errno == errno.ECONNREFUSED:
        emit("inconclusive", "socks5-connect-refused", "connect", "refused", 2)
    emit("inconclusive", "socks5-connect-failed", "connect", "connect-failed", 2)

try:
    conn.settimeout(max(0.001, deadline - time.monotonic()))
    conn.sendall(b"\x05\x01\x00")
except socket.timeout:
    emit("inconclusive", "socks5-write-timeout", "write", "timeout", 2)
except OSError:
    emit("failed", "socks5-write-failed", "write", "write-failed", 1)

data = b""
try:
    while len(data) < 2:
        conn.settimeout(max(0.001, deadline - time.monotonic()))
        chunk = conn.recv(2 - len(data))
        if not chunk:
            break
        data += chunk
except socket.timeout:
    emit("inconclusive", "socks5-read-timeout", "read", "timeout", 2)
except OSError:
    emit("failed", "socks5-read-failed", "read", "read-failed", 1)
finally:
    try:
        conn.close()
    except OSError:
        pass

if data == b"":
    emit("failed", "socks5-eof", "read", "eof", 1)
if len(data) < 2:
    emit("failed", "socks5-short-read", "read", "short-read", 1)
if data[0] != 0x05:
    emit("failed", "socks5-bad-version", "validate", "bad-version", 1)
if data[1] == 0x00:
    emit("ok", "socks5-method-noauth", "validate", "no-auth", 0)
if data[1] == 0xFF:
    emit("failed", "socks5-method-no-acceptable", "validate", "no-acceptable-method", 1)
emit("failed", f"socks5-unsupported-method-{data[1]}", "validate", "unsupported-method", 1)
PY
