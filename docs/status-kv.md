# `psiphon status --kv` contract

`psiphon status --kv` is a line-oriented, machine-readable snapshot intended
for the shell TUI and small scripts. It is derived from the exact same
`compute_status` / `compute_status_extras` state as `psiphon status` and
`psiphon status --json`; there is one state source, three renderers.

## Framing and safety

- Output is UTF-8 text with one `key=value` record per line and a trailing
  newline. No ANSI sequences, box drawing, headings or decorative text.
- Keys match `[a-z0-9_.]+` and are limited to the documented whitelist below.
- Values are escaped so each record stays on one line:
  - `\` is encoded as `\\`;
  - LF is encoded as `\n`;
  - CR is encoded as `\r`;
  - TAB is encoded as `\t`;
  - other control characters are dropped (kept out of terminal/machine output);
  - all other bytes are emitted verbatim.
- Values are data only. Consumers MUST NOT `eval`, `source`/`.` or expand
  shell syntax from the output. Split each line at the first `=`, validate the
  key against the whitelist, decode only the four escapes above, and treat the
  value as text. The TUI parser (`lib/tui.sh`, `tui_load_status`) does exactly
  this.
- `--json` and `--kv` cannot be combined (exit code 2). Exit codes match the
  plain/JSON status: `0` while the supervisor is running, `1` when stopped
  (the KV payload is still complete and valid), `2` for invalid arguments.

## Fields

| Key | Meaning |
| --- | --- |
| `state` | `STOPPED`, `CONNECTING`, `CONNECTED`, `RECONNECTING`, `BACKOFF`, `UPSTREAM_DOWN`, `LOCAL_ERROR`, `UNKNOWN`. |
| `strict_ok` | `1` only for `CONNECTED`, else `0`. |
| `service.running`, `service.pid`, `service.state`, `service.uptime_sec`, `service.restarts`, `service.last_exit`, `service.backoff_sec` | Supervisor state. |
| `client.running`, `client.pid`, `client.generation`, `client.uptime_sec`, `client.active_tunnels` | Tunnel client state and fresh active tunnel count from `NoticeTunnels`. |
| `tunnel.verified`, `tunnel.fresh`, `tunnel.stale`, `tunnel.exit_ip`, `tunnel.country`, `tunnel.server_region`, `tunnel.generation`, `tunnel.last_check`, `tunnel.last_success`, `tunnel.age_sec`, `tunnel.last_result`, `tunnel.last_reason`, `tunnel.error_class` | Verified/fresh tunnel data only; stale exit IP/country/server_region are empty. |
| `listener.port`, `listener.state` | Local listener port (`null`/empty if invalid) and `loopback|wildcard|other|no|unknown`. |
| `watchdog.enabled`, `watchdog.mode`, `watchdog.profile`, `watchdog.daemon_running`, `watchdog.daemon_pid`, `watchdog.core_state`, `watchdog.check_interval_sec`, `watchdog.retry_interval_sec` | Watchdog configuration and daemon/check state. |
| `region.requested`, `region.device` | `EGRESS_REGION` and `DEVICE_REGION` settings. |
| `version.project`, `version.installed`, `version.previous`, `version.rollback_available`, `version.upstream_tag`, `version.upstream_rev`, `version.upstream_sha`, `version.go_version`, `version.arch` | Installed manifest and rollback availability. |
| `memory.gomemlimit`, `memory.gogc`, `memory.rss_kb` | Memory settings and client/supervisor RSS. |
| `logs.client_bytes`, `logs.supervisor_bytes`, `logs.watchdog_bytes` | Current log sizes. |
| `last_error`, `next_command` | Short error code and suggested CLI command. |
| `autostart.enabled` | `AUTOSTART_ENABLED` (`1` when absent in old settings). |
| `http.enabled` | `HTTP_ENABLED` setting. |
| `config.valid` | `1` when `settings.conf` parses and passes validation, else `0`. |

## Related machine-readable commands

- `psiphon status --json` — unchanged schema_version 1 contract.
- `psiphon version --json` — project/installed/previous/rollback and manifest.
- `psiphon update --check --json` — `installed`, `available`, `update_available`.
- `psiphon config schema` — TSV rows: `KEY<TAB>VALUE<TAB>DEFAULT<TAB>ALLOWED<TAB>EFFECT<TAB>EDITABLE`.
- `psiphon regions` — `confirmed`, `generation`, `stale`, `regions`, `observed` (core-notice freshness/generation checked).
- `psiphon export <socks5|http|sing-box|xray|xray-legacy>` — ready-to-paste configuration fragment (`xray` emits the current flat Xray-core `address`/`port` schema; `xray-legacy` retains the legacy `servers` array).
- `psiphon speedtest --json` — structured speed test result; progress/errors go to stderr.
- `psiphon report --output FILE` — local-only masked diagnostic report (never uploaded).
