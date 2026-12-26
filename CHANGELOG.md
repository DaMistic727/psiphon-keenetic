# Changelog

All notable changes to `psiphon-keenetic` are documented in this file.

## 0.4.0 — 2026-12-26

Advanced Networking milestone (Stage P2: PR #11, #12, #15, #14). Adds
multi-instance isolation, configurable Tunnel Pool (`TUNNEL_POOL_SIZE`),
optional static Go `uTLS` `psiphon-probe` across all 4 architectures, and
experimental Keenetic NDM Proxy (`Proxy<N>`) integration — preserving 100%
backward compatibility with single-instance `default` setups,
`TUNNEL_POOL_SIZE=1` and `PROBE_ENGINE=curl` lightweight defaults, transactional
updates/rollback, `schema_version=1` JSON/KV API, and zero mandatory heavy
dependencies.

### Added

- **Multi-instance support (P2-1):**
  - Isolated named instances (`^[a-z0-9][a-z0-9_-]{0,23}$`) with per-instance `settings.conf`, `psiphon.config`, datastore (`/opt/var/lib/psiphon/instances/<name>/data`), runtime/PID/locks/generation/state/logs (`/tmp/psiphon/instances/<name>/{run,state,log}`), while keeping all `default` paths and commands 100% unchanged.
  - Global `-i|--instance <name>` CLI flag and `PSIPHON_INSTANCE` environment variable; `psiphon instance list [--json] | status | create <name> --socks-port <N> [...] | delete <name> --yes [--keep-config]`.
  - Cross-instance static + live `/proc/net/tcp{,6}` port conflict checks and `/proc/meminfo` RAM budget advisory warnings.
  - Sibling-safe `stop_orphans()`, global `S99psiphon start|stop|restart` across `default` and named instances (respecting `AUTOSTART_ENABLED`), and multi-instance transactional `install.sh --update` and `psiphon rollback`.
  - Additive `schema_version=1` JSON/KV field `instance` and TUI header `[<instance>]` indicator.
- **Tunnel Pool (`TUNNEL_POOL_SIZE`, P2-2):**
  - Added `TUNNEL_POOL_SIZE` (`1..8`, default `1`) rendered into `psiphon.config` and `POOL_PROBE_SAMPLES` (`0..8`, default `0` = auto `min(pool, 3)` when `> 1`) per instance.
  - Adapted Watchdog 2.0 for multi-tunnel evaluation: partial degradation (`1 <= active < TUNNEL_POOL_SIZE`) marks `pool_degraded=1` without false rotation when probes pass; `active=0` triggers `tunnel-dead`; multi-sample SOCKS5 trace probing counts distinct egress IPs (`pool_unique_ips`) and detects any `DENY_REGIONS` node hiding in the pool.
  - Added non-blocking technical RAM / `GOMEMLIMIT` advisory warnings (`48 + TUNNEL_POOL_SIZE * 16` MiB formula and `<= 128 MB` RAM warning) in `psiphon doctor` and `psiphon config set`.
  - Extended `status --json` / `status --kv` additively with `tunnel.pool_size`, `tunnel.pool_degraded`, and `tunnel.pool_unique_ips`; compatible with `REGION_POOL`, service-aware checks, and multi-instance.
- **Optional static Go `psiphon-probe` with `uTLS` + HTTP/2 (P2-3):**
  - Added standalone Go module `cmd/psiphon-probe` using `refraction-networking/utls` (`chrome`, `firefox`, `random`), HTTP/2 ALPN (`h2` + HTTP/1.1 fallback), strict **SOCKS5-only** dialer (no `ProxyFromEnvironment`, no direct WAN fallback), strict `context.WithTimeout` / `SIGINT`/`SIGTERM` cancellation, structured JSON (`--json`, including explicit `"browser_emulation":"tls-h2-only"` note) and watchdog-compatible `--kv` output for `youtube`, `gemini`, `aistudio`, `custom`, and `diag` modes.
  - Added `PROBE_ENGINE=curl|utls` (default `curl` lightweight mode) and `PROBE_TLS_PROFILE=chrome|firefox|random`, `psiphon probe status|diag|test`, and automatic fallback to POSIX `curl` modules whenever the optional `psiphon-probe` binary is absent.
  - Packaged `psiphon-probe-<ver>-<arch>.tar.gz` as separate optional release assets across `aarch64`, `armv7`, `mipsel`, and `mips` (reproducible static builds, QEMU user-mode smoke tests, `go test -race`, and `govulncheck` audit in CI — zero size bloat added to main router tarballs).
- **Keenetic NDM Proxy integration (`experimental`, P2-4):**
  - Added `sbin/psiphon-ndm`, `psiphon [-i <name>] ndm status|setup|remove`, and conditional TUI menu entry (`Settings -> Keenetic NDM Proxy (experimental)` when `ndmc` is present).
  - Implements KeeneticOS/NetcrazeOS `>= 3.9` + `proxy` component capability detection, safe loopback binding (`proxy upstream 127.0.0.1 <SOCKS_PORT>`, `proxy protocol socks5`, no `socks5-udp`), idempotent setup/remove, foreign `Proxy<N>` ownership protection, read-only coexistence detection (`awg-manager`, `FIRC`, `XKeen`, `Hydra`), and strict non-interference with user routing policies (`ip policy` / `ip global` are never modified).
  - Marked as `experimental` pending physical Keenetic/Netcraze hardware verification; added `docs/ndm-proxy-field-test.md`.

### Fixed

- **`psiphon-probe` randomized uTLS TLS 1.3 key-share/group consistency (`36231d3`):**
  - Fixed intermittent `tls: CurvePreferences includes unsupported curve` HRR failures (~14% under `refraction-networking/utls v1.8.2` `HelloRandomized`) by switching `--profile random` to `HelloRandomizedALPN` with consistent TLS 1.3 weights (`TLSVersMax_Set_VersionTLS13=1.0`, `CurveIDs_Append_X25519=1.0`, `FirstKeyShare_Set_CurveP256=0.0`, `KeyShare_Append_RandomGroups=1.0`) and `MinVersion=TLS 1.2`, preserving post-quantum `X25519MLKEM768`, ALPN `h2`/`http/1.1`, RC4 exclusion, and per-connection randomization.
- **CI test job budget:** increased `Shell lint and Alpine tests` job timeout from 30m to 45m to accommodate the expanded 46-file Alpine BusyBox `ash` + Go `-race` test suite.

## 0.3.0 — 2026-12-25

Intelligent Watchdog milestone (Stage P1: PR #7, #8, #9, #10). Adds region
pools, protocol policy controls, modular POSIX service-aware health checks
(YouTube, Gemini, Google AI Studio, Custom), Watchdog 2.0 post-rotation
validation, Turbo Mode, adaptive scheduler intervals, multi-stream speedtest,
and additive `schema_version=1` JSON/KV API fields — while keeping all
resource-heavy checks opt-in (`WATCHDOG_PROFILE=lite` default) and zero new
router dependencies (no `curl-impersonate`, no Docker, no systemd).

### Added

- **Region pool & tmpfs runtime state (`REGION_POOL`, PR #7):**
  - Added `REGION_POOL`, `REGION_POOL_FALLBACK_AUTO`, and `psiphon pool [show|<CC...>|clear]`.
  - Automatic pool rotation stores `active_region`, `last_good_region`, `pool_failures`, and `pool_exhausted_at` exclusively in tmpfs (`/tmp/psiphon/state/region.state`) so USB/UBIFS flash (`settings.conf`) is never churned.
  - Prioritizes pool countries present in fresh `NoticeAvailableEgressRegions`; retries `last_good_region` before optional `REGION_POOL_FALLBACK_AUTO=1` or entering bounded `BACKOFF` (`pool-exhausted`).
- **Protocol policy & tactics control (`PROTOCOL_POLICY`, PR #7):**
  - Added `PROTOCOL_POLICY` (`dpi-auto` default, `no-inproxy`, `direct-tcp`) and `DISABLE_TACTICS` (`0` default) rendered safely into `psiphon.config` by `sbin/psiphon-run`, with `psiphon doctor` DPI/RAM warnings.
- **Modular POSIX service-aware health checks (PR #8):**
  - Added `sbin/psiphon-check-youtube` (GL parsing, `DENY_REGIONS`, `country-mismatch`, stalled-tunnel confirmation via backup 204, `SEEK_GL_RU`, optional RSS `/watch` captcha skipping `/shorts/`, optional `youtubei/v1/next` comments check).
  - Added `sbin/psiphon-check-gemini` (Gemini `/app` + `StreamGenerate` `1060` refusal / `SWML_DESCRIPTION` / `/sorry` + Google Search `DENY_REGIONS` check, plus `--aistudio` Google AI Studio availability check).
  - Added `sbin/psiphon-check-custom` (strict `https://` URL whitelist `<=256` chars, `--max-filesize 262144`, fixed-string `grep -F` matching, `5xx` -> `inconclusive`).
  - Extended `WATCHDOG_PROFILE` (`lite|generic|google|youtube|gemini|aistudio|ai|custom`) and independent `CHECK_*` toggles/intervals (all disabled by default), with contradiction validation (`SEEK_GL_RU` vs Gemini/AI Studio/`RU` in `DENY_REGIONS`).
- **Watchdog 2.0 Core, Turbo Mode & adaptive intervals (PR #9):**
  - Unified `NoticeConnectedServerRegion`, `NoticeTunnels`, and `NoticeAvailableEgressRegions` parsing into shared `lib/notices.sh` (allowlisted only for `bin/psiphon` and `sbin/psiphon-watchdog`).
  - Integrated service-check modules into `sbin/psiphon-watchdog` with per-generation interval caching in `watchdog.state` (preserving `WATCHDOG_PROFILE=google` backward compatibility).
  - Added full post-rotation validation and bounded immediate retry chains (`MAX_IMMEDIATE_ROTATIONS=1..5`, default `1`), strictly guarded by remaining `MAX_ROTATIONS_PER_HOUR` (`PSIPHON_ROTATION_BUDGET`), WAN re-verification (immediate `UPSTREAM_DOWN` on WAN drop), `REGION_POOL` exhaustion, and accurate `rotation_count` accounting in `psiphon-watchdogd`.
  - Added `TURBO_MODE=0|1` (rotates on 1st confirmed slow test while keeping speed-endpoint outage protection) and allowed `MIN_THROUGHPUT_KBPS=0` (disabled).
  - Added adaptive scheduler intervals in `sbin/psiphon-watchdogd`: `UPSTREAM_DOWN` step-up (`RETRY -> min(2*RETRY, CHECK) -> CHECK`) and optional `STABLE_CHECK_INTERVAL_SEC` after `>= 6` consecutive `OK` in the same generation.
- **CLI, TUI, additive JSON/KV API & installer flags (PR #10):**
  - Added `psiphon check --service generic|youtube|gemini|aistudio|custom|all`.
  - Added `psiphon speedtest --parallel 1..4` with automatic `curl --parallel` detection and graceful fallback to 1 stream.
  - Extended `psiphon status --json` (`schema_version=1`) and `psiphon status --kv` additively with `region.pool/active/last_good`, `watchdog.turbo_mode/checks_enabled`, freshness-guarded `services.{youtube,gemini,aistudio,custom}`, and `protocol.{policy,disable_tactics}`.
  - Updated TUI (`lib/tui.sh`, `lib/i18n.sh` EN+RU) to display server region, active tunnels, region pool, service verdicts, and edit all new P1 settings while preserving v0.2.0 golden fixtures.
  - Added optional `install.sh` flags: `--region DE,NL,FR`, `--profile`, `--turbo`, `--seek-gl-ru`, `--protocol-policy`.
  - Verified transactional `v0.2.2 -> v0.3.0 -> v0.2.2` update and rollback with zero dangling `psiphon-check-*` symlinks.

## 0.2.2 — 2026-12-25

Reliability and compatibility release (Stage P0) establishing a verified
foundation for Watchdog 2.0 (`v0.3.0`). Existing CLI exit codes, transactional
update/rollback semantics, single-tunnel defaults, `schema_version=1` JSON API,
and pinned upstream Psiphon `v2.0.44` security build are preserved.

### Added

- **Fresh core notice parsing (`ConnectedServerRegion` and `Tunnels`):**
  - `sbin/psiphon-watchdog` and `bin/psiphon` now parse
    `NoticeConnectedServerRegion` and `NoticeTunnels` from `client.log.1` and
    `client.log`, bound to the active `generation` and `client_started` epoch
    (resetting on every `psiphon-run: starting ` marker, enforcing
    `[client_started - 2, now + 300]`, and clearing `serverRegion` inline when
    `NoticeTunnels count=0` arrives).
  - `watchdog.state` persists `last_server_region` and `last_tunnels_count`
    with generation-reset and freeze-on-failed-eval guarantees; `tunnel-dead`
    failures also commit fresh `Tunnels=0` and clear stale `server_region`.
  - `psiphon status --json` (`schema_version=1`, strictly additive) and
    `psiphon status --kv` expose `client.active_tunnels` and
    `tunnel.server_region` (falling back to `watchdog.state` only when the
    state is fresh and `OK`).
- **Listener preflight across IPv4, IPv6, wildcard, LE and BE architectures:**
  - `etc/init.d/S99psiphon` checks SOCKS5 and enabled HTTP port availability
    via `/proc/net/tcp` and `/proc/net/tcp6` before spawning the supervisor,
    detecting IPv4 `0.0.0.0`/`127.0.0.1` (LE+BE) and IPv6 `::` /
    `::ffff:0.0.0.0` / `::ffff:127.0.0.1` (LE+BE) collisions while ignoring
    non-colliding specific IPv4 addresses (e.g. `192.168.1.1`) and pure IPv6
    `::1`. Foreign processes are never killed and ports are never silently
    changed.
  - Added a post-preflight bind-race guard in `S99psiphon` inspecting newly
    appended `client.log` lines for `SocksProxyPortInUse` /
    `HttpProxyPortInUse` (polling briefly for slow-starting MIPS routers and
    breaking early on `ListeningSocksProxyPort` or an active listener), cleanly
    stopping the supervisor on bind race while ignoring stale notices from
    prior launches.
  - `install.sh` applies the same exact collision rules with own-vs-foreign
    socket inode matching (`/proc/<client_pid>/fd/*`) across fresh install,
    reinstall, and `--update`.
- **Legacy Xray export compatibility option (`xray-legacy`):**
  - Added `psiphon export xray-legacy` (and whitelisted it in TUI export save)
    preserving the legacy `settings.servers` array format for older V2Ray /
    Xray builds.

### Changed

- **Updated `psiphon export xray` to current `Xray-core` flat schema:**
  - Verified against upstream `XTLS/Xray-core v26.12.22` (`infra/conf/socks.go`
    and `infra/conf/http.go`, which hard-error on removed `settings.servers`)
    and validated with `xray run -test`. `psiphon export xray` now emits flat
    `{"address": "127.0.0.1", "port": <N>}` for both `socks` and `http`
    outbounds.
- **Bounded bulk speed test timeout:**
  - `sbin/psiphon-watchdog` bounds bulk download `--max-time` to `30..60s`
    (`clamp(BULK_TEST_MB * 10, 30, 60)`) instead of a fixed `120s`.

### Fixed

- **Watchdog false rotations on `speed.cloudflare.com` outages:**
  - `sbin/psiphon-watchdog` now separates measurement endpoint unavailability
    (HTTP `!= 200`, empty `200`, or `curl` error while an immediate post-speed
    `liveness_once` returns HTTP `204`), tunnel failure (`curl` error + failed
    post-speed liveness -> `tunnel-dead` / `speed-curl-rc-<rc>`), and confirmed
    low throughput (HTTP `200` with `size > 0`, or timeout `rc=28` with HTTP
    `200` and `size >= 50000` over a live tunnel). Endpoint unavailability
    preserves `slow_fail_count` and never triggers rotation.
- **Consistent `free` / `conflict` / `unknown` listener semantics and `awk` error handling:**
  - Unified `init_port_conflict_check()`, `port_conflict_check()`,
    `port_listener_state()`, and `doctor_port_state()` so unreadable
    `/proc/net/tcp` or failed `awk` reads never collapse into false `free` or
    `no` results; all four consistently return `unknown` unless a positive
    conflict/listener was observed in a successfully parsed table.

### Tests and CI

- Added three dedicated P0 regression suites: `tests/test_p0_watchdog.sh` (66
  checks), `tests/test_p0_preflight.sh` (84 checks), and
  `tests/test_p0_xray_export.sh` (12 checks), plus `PSIPHON_NET_TCP6_FILE`
  isolation in `tests/lib.sh`.
- Verified full regression suite on combined `main` under `dash` (38 files,
  4411/4411 passed), Alpine BusyBox `ash` CI, minimal BusyBox `tar` CI,
  `shellcheck -s sh`, `actionlint`, `govulncheck`, reproducible builds + QEMU
  smoke for all 4 architectures, and live `Xray 26.12.22` (`xray run -test`).

## 0.2.1 — 2026-12-22

BusyBox compatibility hotfix for the v0.2.0 installer. CLI contracts,
configuration format, transaction semantics, runtime dependencies and the
pinned upstream security build are unchanged; the approved TUI layout is kept
except that all menu Back items now use the `b` key instead of numeric
shortcuts as requested.

### Changed

- All TUI menu Back entries now display and accept the `b` key (case-insensitive)
  instead of numeric shortcuts; the main menu Exit item remains `0`. Numeric
  keys that previously acted as Back are no longer bound to Back; golden
  snapshots and PTY navigation tests cover every menu.

### Fixed

- Archive inspection now works with BusyBox tar builds that do not enable
  automatic gzip detection (`FEATURE_TAR_AUTODETECT`): verbose member type
  inspection uses `tar -tzvf` (explicit `-z`), and listing/extraction keep
  explicit gzip flags (`tar -tzf`, `tar -xzf`). This fixes the reported
  Keenetic install failure `install.sh: failed to inspect archive`.
- Hardlink detection in verbose archive inspection now also recognizes the
  BusyBox verbose format (regular-file mode line with a ` -> target` suffix),
  so the existing pre-extraction rejection of symlinks, hardlinks and other
  non-regular member types holds with BusyBox tar as well as GNU/BSD tar.
- SHA-256 verification, path traversal/absolute path rejection, single
  top-level directory validation and member type checks remain enforced
  before extraction.
- Tar failure diagnostics now include the first stderr line from tar,
  sanitized of terminal control sequences and truncated to a bounded length,
  while missing/empty diagnostics still fail closed with the original message.

### Tests and CI

- Retained the existing Alpine BusyBox ash full-suite CI job and added a
  separate mandatory installer compatibility job in a minimal Alpine
  environment with stock BusyBox tar and without GNU `tar`/coreutils packages;
  the job verifies that PATH/command resolution uses BusyBox tar.
- Added deterministic BusyBox-without-`FEATURE_TAR_AUTODETECT` regression
  coverage for fresh install, update, corrupted archives with valid checksums,
  unsafe archive paths/member types (traversal, absolute path, symlink,
  hardlink, FIFO), explicit `-z` on every gzip tar call, and bounded/sanitized
  tar diagnostics.
- Added stock BusyBox install/update/corrupted/unsafe archive coverage and
  updated workflow/metadata assertions.

## 0.2.0 — 2026-12-22

Minimal TUI/UX and backend UX release built on the v0.1.3 reliability
baseline. No new daemon or runtime dependency was added; existing v0.1.x CLI
and config contracts are preserved.

### Added

- Shared terminal formatting/UI module (`lib/ui.sh`, `lib/i18n.sh`): thin
  Unicode frames, cyan titles, semantic colors, `NO_COLOR` (frames preserved),
  plain/ASCII fallbacks for `TERM=dumb`/`PSIPHON_PLAIN`, locale-independent
  UTF-8 width/truncation/wrapping and sanitization; embedded copies in
  standalone `install.sh`/`uninstall.sh` stay in sync via `tools/sync-ui.sh`.
- Interactive line-oriented TUI (`lib/tui.sh`): exactly five top-level
  sections (Connection, Settings, Diagnostics, Update, Uninstall), safe
  terminal restoration, alternate screen with `PSIPHON_TUI_ALTSCREEN=0`,
  Ctrl+C/EOF/SIGTERM handling, Russian localization and golden/PTY coverage.
- Backend UX extensions: `status --kv` (`docs/status-kv.md`), `config schema`
  and `config set KEY VALUE [--apply]`, `autostart [status|on|off]`, `regions`
  freshness/generation reporting, `export socks5|http|sing-box|xray`,
  `logs --follow`, `update --check --json`, `version --json`,
  `speedtest [--size MB] [--json]` over the local SOCKS5 listener only, and a
  locally generated masked diagnostic `report`.
- Autostart guard in `S99psiphon`/`AUTOSTART_ENABLED`: disabling boot start
  keeps manual start, update, rollback and stopped/running state working.

### Security and reliability

- Numeric validation uses canonical unsigned decimals (no leading zeros such
  as `08`/`010`, bounded length, range checks before arithmetic) across
  `speedtest --size`, `config set`, TUI menu/region selection and watchdog
  settings; invalid input fails cleanly without corrupting settings.
- Diagnostic report masks quoted JSON token/password values as well as
  headers/IP/MAC/`ClientAddress`; temp files use `mktemp`, publication is
  exact-path without directory-symlink following or nested moves (BusyBox/GNU
  `-T` with BSD fallback), preserves 0600 and `--force` semantics.
- `DENY_REGIONS` can be cleared through CLI `config set DENY_REGIONS ""` and
  through the TUI editor sentinel `clear` (also `none`/`-`), while blank input
  still cancels editing.
- `logs --follow` uses a private temporary directory and cleans up its sleep
  helper; `speedtest` terminates in-flight curl and removes its temp directory
  on SIGINT/SIGTERM, and JSON errors are single-line escaped.
- TUI signal handling closes races before line reads and backend actions;
  UTF-8 width/truncate fast paths accept only printable ASCII.

### Tests and packaging

- New suites for shared UI, TUI golden snapshots, PTY interaction, backend
  extensions/lifecycle, numeric/DENY/report regressions and update/rollback
  between v0.1.3 and v0.2.0; packaging and CI include `lib/*.sh` and
  `tools/*.sh`.

## 0.1.3 — 2026-12-22

Reliability, security and lifecycle release for v0.1.x. No router runtime
dependencies were added; `GOMEMLIMIT=64MiB`, `GOGC=50`, the single-tunnel
model and the existing CLI/config formats are preserved.

### Added

- Unified operation lock for install/update/uninstall/start/stop/restart/
  rotate/region/watchdog changes with atomic metadata, stale-lock recovery,
  PID-reuse protection and re-entry through the inherited lock token.
  Fixed-lock inspection/reaping/publication is serialized through a
  per-participant bakery gate, and the watchdog check lock is published as an
  atomic symlink with PID/start/op metadata; concurrent recovery or a paused
  stale check cannot delete a live lock.
- Transactional update/rollback:
  - one previous working version is kept next to the active version;
  - `.transaction` phases (`prepared`/`activating`/`committed`) with `sync`;
  - unfinished transactions are recovered by the installer, CLI and init;
  - non-update reinstalls with explicit config flags snapshot the previous
    settings in `$LIB_DIR/.settings.prev` before the transaction; recovery
    restores the snapshot, and failed snapshot/backup restoration is reported
    as a recovery failure without deleting the transaction;
  - automatic rollback when activation/verification fails;
  - manual `psiphon rollback`;
  - stopped services remain stopped after successful or failed updates and
    after rollback.
- Log rotation by the supervisor even when the watchdog is disabled
  (`LOG_MAX_KB`/`LOG_KEEP_KB` preserved, inode-safe truncation, tmpfs-full
  fallback, no extra daemon).
- Derived service/tunnel state model: `STOPPED`, `CONNECTING`, `CONNECTED`,
  `RECONNECTING`, `BACKOFF`, `UPSTREAM_DOWN`, `LOCAL_ERROR`, `UNKNOWN`.
- `psiphon status --json` (stable schema v1), `psiphon status --strict`,
  `psiphon version`, `psiphon wait [--timeout SEC] [--interval SEC]`,
  `psiphon update --check`.
- Watchdog independent backup trace check to avoid rotation when only one
  liveness resource is unavailable; persisted `last_error_class`
  (`wan`/`dns`/`tls`/`socks5`/`endpoint`).
- Process identity records (`.start` start-time tokens) and exact argv
  ownership validation for supervisor/client/watchdog/orphans.
- Extended `psiphon doctor`: free RAM, tmpfs space, config/template
  validation, pending transaction, incomplete previous version, orphan
  processes and existing checks.
- Regression test suites under `tests/test_v013_*.sh`.

### Changed

- `install.sh`/`bin/psiphon` use curl connect/total timeouts, bounded retries
  and retry delays; temporary directories are unique (`mktemp -d`) with mode
  0700; free space is checked in both `/opt` and `/tmp`.
- Archive extraction validates paths and member types before extracting
  (no absolute paths, `..`, symlinks or hardlinks).
- Watchdog handles wall-clock rollback/future timestamps without sticking in
  startup grace/backoff; rotation/readiness deadlines use monotonic time.
- `psiphon status` hides stale or wrong-generation exit IP/country and labels
  unverified data explicitly; `status` exit-code semantics (0 supervisor
  running, 1 stopped) are unchanged.
- Process scanning uses exact argv paths and one-pass project matching.
- CI pins upstream to `v2.0.44` (`97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21`),
  pins all GitHub Actions to full commit SHAs, applies the verified
  downstream dependency/toolchain patch (`patches/upstream-v2.0.44-security.patch`),
  builds reproducible archives (binary rebuild comparison plus deterministic
  manifest with `UPSTREAM_SHA`, `GO_VERSION`, downstream patch SHA,
  `PION_DTLS_V3`, `GOLANG_X_NET`, `BUILD_DATE`, `SOURCE_DATE_EPOCH`),
  requires a clean `govulncheck` result and provenance attestations, and
  never overwrites existing release assets.

### Security

- `PSIPHON_LOCK_HELD` is validated against the live lock token instead of a
  spoofable `1` flag.
- No TLS verification bypass was added to installer/update paths.
- Applied a verified downstream security patch over pinned upstream
  `psiphon-tunnel-core v2.0.44` (upstream SHA unchanged): Go `1.26.12`,
  `github.com/pion/dtls/v3 v3.1.14`, `golang.org/x/net v0.64.0` and the
  minimal MVS closure, with vendor/license checks, reproducible builds and
  `govulncheck` reporting no vulnerabilities. No upstream `master` switch.
- Added `SECURITY.md`, downstream patch provenance documentation and issue
  templates, including a router bug-report form.

### Documentation

- README updated for v0.1.3 commands, state model, update/rollback, log
  rotation, JSON schema, security and troubleshooting.
- `V0.1.3_REPORT.md` contains the release audit, test matrix and manual
  router checklist.
- P1.3 partial server rotation is documented as NO-GO: upstream
  `psiphon-tunnel-core` v2.0.44 has no supported live rotation API; `rotate`
  remains a full datastore reset recovery step and does not guarantee a new
  exit IP.

### Known issues

- Upstream `psiphon-tunnel-core` remains pinned at `v2.0.44`; the security
  fixes are carried as a verified downstream patch limited to `go.mod`,
  `go.sum` and `vendor/**` (`patches/UPSTREAM_PATCH.md`). The patch must be
  re-verified or rebased when moving to a newer upstream release. No
  reachable vulnerabilities are reported by `govulncheck v1.1.4` on the
  patched tree.

## 0.1.2

- Added standalone `uninstall.sh`, `psiphon remove` alias, exhaustive process
  and temporary-file cleanup, and refreshed end-user README.

## 0.1.1

- DPI-friendly defaults, 90s startup/readiness timeouts, `psiphon restart`
  and interactive installer wizard via `/dev/tty`.

## 0.1.0

- Initial native `psiphon-tunnel-core` integration for Keenetic/Entware with
  supervisor, watchdog and SOCKS5/HTTP loopback listeners.
