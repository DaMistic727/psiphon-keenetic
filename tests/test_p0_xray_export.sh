#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (P0.3 Xray export compatibility):
# - psiphon export xray outputs current flat Xray-core format
#   (settings.address + settings.port, without removed settings.servers)
#   for both socks and http outbounds, matching XTLS/Xray-core v26.12.22
#   infra/conf/socks.go and infra/conf/http.go.
# - psiphon export xray-legacy retains legacy settings.servers array format
#   for older V2Ray / pre-removal Xray builds.
# - JSON validity, integer port types, custom ports, HTTP on/off, no ANSI.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

seed_export_settings() {
    _ses_socks=$1
    _ses_http_en=$2
    _ses_http_port=$3
    mkdir -p "$(dirname "$SETTINGS")"
    cat > "$SETTINGS" <<EOF
EGRESS_REGION=""
DEVICE_REGION=""
SOCKS_PORT=$_ses_socks
HTTP_ENABLED=$_ses_http_en
HTTP_PORT=$_ses_http_port
SSH_CHANNEL_WINDOW=32
GOMEMLIMIT="64MiB"
WATCHDOG_ENABLED=1
WATCHDOG_MODE=daemon
AUTOSTART_ENABLED=1
EOF
}

validate_xray_flat() {
    python3 - "$1" "$2" "$3" "$4" <<'PY'
import json, sys
path, socks_port, http_enabled, http_port = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
with open(path, 'r', encoding='utf-8') as f:
    doc = json.load(f)
assert isinstance(doc, dict) and list(doc.keys()) == ["outbounds"], f"unexpected top keys: {doc}"
outs = doc["outbounds"]
expected_len = 2 if http_enabled else 1
assert len(outs) == expected_len, f"expected {expected_len} outbounds, got {len(outs)}"

s = outs[0]
assert s["tag"] == "psiphon-socks" and s["protocol"] == "socks", s
ss = s["settings"]
assert "servers" not in ss, f"removed legacy servers key present in socks: {ss}"
assert ss["address"] == "127.0.0.1", ss
assert type(ss["port"]) is int and ss["port"] == socks_port, ss

if http_enabled:
    h = outs[1]
    assert h["tag"] == "psiphon-http" and h["protocol"] == "http", h
    hs = h["settings"]
    assert "servers" not in hs, f"removed legacy servers key present in http: {hs}"
    assert hs["address"] == "127.0.0.1", hs
    assert type(hs["port"]) is int and hs["port"] == http_port, hs
PY
}

validate_xray_legacy() {
    python3 - "$1" "$2" "$3" "$4" <<'PY'
import json, sys
path, socks_port, http_enabled, http_port = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
with open(path, 'r', encoding='utf-8') as f:
    doc = json.load(f)
outs = doc["outbounds"]
expected_len = 2 if http_enabled else 1
assert len(outs) == expected_len, f"expected {expected_len} outbounds, got {len(outs)}"

s = outs[0]
assert s["tag"] == "psiphon-socks" and s["protocol"] == "socks", s
srv = s["settings"]["servers"]
assert isinstance(srv, list) and len(srv) == 1, srv
assert srv[0]["address"] == "127.0.0.1" and type(srv[0]["port"]) is int and srv[0]["port"] == socks_port, srv

if http_enabled:
    h = outs[1]
    assert h["tag"] == "psiphon-http" and h["protocol"] == "http", h
    hsrv = h["settings"]["servers"]
    assert isinstance(hsrv, list) and len(hsrv) == 1, hsrv
    assert hsrv[0]["address"] == "127.0.0.1" and type(hsrv[0]["port"]) is int and hsrv[0]["port"] == http_port, hsrv
PY
}

printf '\n--- export xray flat format (HTTP disabled) ---\n'
reset_runtime
seed_export_settings 10810 0 8080
run_cli export xray
assert_rc "export xray (HTTP off) exits 0" 0 "$WD_RC"
if validate_xray_flat "$ROOT/out" 10810 0 8080 2>"$ROOT/py.err"; then
    pass "export xray (HTTP off) matches flat Xray-core schema"
else
    fail "export xray (HTTP off) matches flat Xray-core schema: $(cat "$ROOT/py.err")"
fi
if grep -F -q '"servers"' "$ROOT/out"; then
    fail "export xray must not contain removed servers key"
else
    pass "export xray omits removed servers key"
fi

printf '\n--- export xray flat format (HTTP enabled, custom ports) ---\n'
seed_export_settings 10825 1 18085
run_cli export xray
assert_rc "export xray (HTTP on) exits 0" 0 "$WD_RC"
if validate_xray_flat "$ROOT/out" 10825 1 18085 2>"$ROOT/py.err"; then
    pass "export xray (HTTP on) matches flat Xray-core schema for socks & http"
else
    fail "export xray (HTTP on) matches flat Xray-core schema: $(cat "$ROOT/py.err")"
fi

printf '\n--- export xray-legacy retains legacy servers array format ---\n'
seed_export_settings 10810 0 8080
run_cli export xray-legacy
assert_rc "export xray-legacy (HTTP off) exits 0" 0 "$WD_RC"
if validate_xray_legacy "$ROOT/out" 10810 0 8080 2>"$ROOT/py.err"; then
    pass "export xray-legacy (HTTP off) matches legacy servers schema"
else
    fail "export xray-legacy (HTTP off) matches legacy servers schema: $(cat "$ROOT/py.err")"
fi

seed_export_settings 10825 1 18085
run_cli export xray-legacy
assert_rc "export xray-legacy (HTTP on) exits 0" 0 "$WD_RC"
if validate_xray_legacy "$ROOT/out" 10825 1 18085 2>"$ROOT/py.err"; then
    pass "export xray-legacy (HTTP on) matches legacy servers schema for socks & http"
else
    fail "export xray-legacy (HTTP on) matches legacy servers schema: $(cat "$ROOT/py.err")"
fi

printf '\n--- usage and unknown format ---\n'
run_cli export
assert_rc "export without arg exits 2" 2 "$WD_RC"
assert_file_contains "export usage lists xray-legacy" "$ROOT/err" "xray-legacy"

run_cli export bogus
assert_rc "export unknown format exits 2" 2 "$WD_RC"

finish_tests
