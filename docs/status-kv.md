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
| `instance` | Active instance name (`default` or named instance). |
| `state` | `STOPPED`, `CONNECTING`, `CONNECTED`, `RECONNECTING`, `BACKOFF`, `UPSTREAM_DOWN`, `LOCAL_ERROR`, `UNKNOWN`. |
| `strict_ok` | `1` only for `CONNECTED`, else `0`. |
| `service.running`, `service.pid`, `service.state`, `service.uptime_sec`, `service.restarts`, `service.last_exit`, `service.backoff_sec` | Supervisor state. |
| `client.running`, `client.pid`, `client.generation`, `client.uptime_sec`, `client.active_tunnels` | Tunnel client state and fresh active tunnel count from `NoticeTunnels`. |
| `tunnel.verified`, `tunnel.fresh`, `tunnel.stale`, `tunnel.exit_ip`, `tunnel.country`, `tunnel.server_region`, `tunnel.generation`, `tunnel.last_check`, `tunnel.last_success`, `tunnel.age_sec`, `tunnel.last_result`, `tunnel.last_reason`, `tunnel.error_class`, `tunnel.pool_size`, `tunnel.pool_degraded`, `tunnel.pool_unique_ips` | Verified/fresh tunnel data only; stale exit IP/country/server_region are empty. `pool_*` fields report configured `TUNNEL_POOL_SIZE`, partial pool degradation (`0\|1`), and distinct egress IPs observed across pool trace samples. |
| `listener.port`, `listener.state` | Local listener port (`null`/empty if invalid) and `loopback|wildcard|other|no|unknown`. |
| `watchdog.enabled`, `watchdog.mode`, `watchdog.profile`, `watchdog.daemon_running`, `watchdog.daemon_pid`, `watchdog.core_state`, `watchdog.check_interval_sec`, `watchdog.retry_interval_sec`, `watchdog.turbo_mode`, `watchdog.checks_enabled` | Watchdog configuration, daemon/check state, Turbo Mode flag, and CSV of active service checks. |
| `region.requested`, `region.device`, `region.pool`, `region.active`, `region.last_good` | Requested `EGRESS_REGION`, `DEVICE_REGION`, configured `REGION_POOL`, and tmpfs runtime active/last-good pool region. |
| `services.youtube`, `services.gemini`, `services.aistudio`, `services.custom` | Fresh per-generation verdicts of currently enabled service checks whose timestamp is non-future and within that service's effective freshness window (empty / `null` when disabled, expired, future-dated, or not yet run). |
| `protocol.policy`, `protocol.disable_tactics` | Configured `PROTOCOL_POLICY` (`dpi-auto\|no-inproxy\|direct-tcp`) and `DISABLE_TACTICS` (`0\|1`). |
| `protocol.dpi_protection`, `protocol.dpi_protection_active`, `protocol.dpi_restart_required` | Configured `DPI_PROTECTION` (`default\|experimental`), mode found in rendered `psiphon.config` (`default\|experimental\|unknown`), and `1` when the running service needs a restart to apply a changed mode. |
| `protocol.transport`, `protocol.is_replay` | Last observed tunnel protocol (`ConnectedServer`/`ActiveTunnel`) and replay flag (`1\|0`); empty when diagnostics are unavailable (default mode). |
| `protocol.establish_sec`, `protocol.dial_attempts`, `protocol.dial_successes`, `protocol.dial_failures`, `protocol.reconnects`, `protocol.fragmentor_events`, `protocol.last_connect_error` | Current-generation experimental-mode diagnostics: approximate time from client start to first `ConnectedServer`, attempt/success/failure counters, repeated establishment cycles, `Fragmentor` notice count, and coarse last error class (`timeout\|refused\|reset\|eof\|dns\|tls\|network\|canceled\|other\|none`); empty when diagnostics are unavailable. Raw diagnostic messages, IPs, hostnames and tokens are never emitted. |
| `version.project`, `version.installed`, `version.previous`, `version.rollback_available`, `version.upstream_tag`, `version.upstream_rev`, `version.upstream_sha`, `version.go_version`, `version.arch` | Installed manifest and rollback availability. |
| `memory.gomemlimit`, `memory.gogc`, `memory.rss_kb` | Memory settings and client/supervisor RSS. |
| `logs.client_bytes`, `logs.supervisor_bytes`, `logs.watchdog_bytes` | Current log sizes. |
| `last_error`, `next_command` | Short error code and suggested CLI command. |
| `autostart.enabled` | `AUTOSTART_ENABLED` (`1` when absent in old settings). |
| `http.enabled` | `HTTP_ENABLED` setting. |
| `config.valid` | `1` when `settings.conf` parses and passes validation, else `0`. |
| `ndm.capable` | `1` when `ndmc` is present (Keenetic/Netcraze router environment), else `0`. |

## Related machine-readable commands

- `psiphon status --json` — unchanged schema_version 1 contract.
- `psiphon version --json` — project/installed/previous/rollback and manifest.
- `psiphon update --check --json` — `installed`, `available`, `update_available`.
- `psiphon config schema` — TSV rows: `KEY<TAB>VALUE<TAB>DEFAULT<TAB>ALLOWED<TAB>EFFECT<TAB>EDITABLE`.
- `psiphon regions` — `confirmed`, `generation`, `stale`, `regions`, `observed` (core-notice freshness/generation checked).
- `psiphon export <socks5|http|sing-box|xray|xray-legacy>` — ready-to-paste configuration fragment (`xray` emits the current flat Xray-core `address`/`port` schema; `xray-legacy` retains the legacy `servers` array).
- `psiphon speedtest [--size 1..32] [--parallel 1..4] --json` — structured speed test result (graceful fallback to 1 stream if `curl` lacks `--parallel`); progress/errors go to stderr.
- `psiphon check --service <generic|youtube|gemini|aistudio|custom|all>` — direct service-aware check returning structured `verdict=... detail=...`.
- `psiphon pool [show|<CC...>|clear]` — manage `REGION_POOL` and inspect tmpfs runtime `active_region` / `last_good_region`.
- `psiphon instance <list [--json]|status|create <name> --socks-port <N>|delete <name> --yes>` — manage isolated named instances (use `psiphon -i <name> <command>` to target one).
- `psiphon probe <status|diag|test <mode>>` — inspect and run optional static Go `uTLS` `psiphon-probe` (`PROBE_ENGINE=curl|utls`, strictly SOCKS5-only).
- `psiphon ndm <status|setup|remove>` — optional (`experimental`) Keenetic/Netcraze NDM `Proxy<N>` loopback integration (never modifies user routing policies).
- `psiphon report --output FILE` — local-only masked diagnostic report (never uploaded).
