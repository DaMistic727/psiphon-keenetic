# Changelog

All notable changes to `psiphon-keenetic` are documented in this file.

## 0.4.3 — 2026-12-29

Compatibility and update-transaction reliability release. Fixes the regressions
that left Netcraze NC-1812 (BusyBox 1.38, minimal Entware) unable to update in
`v0.4.1`/`v0.4.2`, moves SOCKS5 readiness to a single Go helper, and adds a
minimal Keenetic compatibility CI profile. No new user features; upstream
`psiphon-tunnel-core` remains pinned to `v2.0.44` with the downstream security
patch. Physical NC-1812 verification is still required (documented limitation).

### Fixed

- **Unified SOCKS5 readiness helper (`cmd/psiphon-probe --mode socks5`):**
  - Implemented strict RFC 1928 method negotiation in Go standard library
    (`net` + absolute connect/write/read deadline), loopback-only target,
    structured JSON/KV result fields (`verdict`, `detail`, `stage`, `reason`,
    `deadline_ms`, `duration_ms`) and exit codes; no upstream `CONNECT`, no
    WAN requirement. Capability advertised by `--version` is
    `ops=socks5-check-v1`.
  - Removed the shell `nc -w`/`timeout`/`dd`/`od -b` and log-fallback checks
    from `install.sh` and `bin/psiphon`. `lib/health.sh` is the single shell
    wrapper with an outer watchdog; `tools/sync-health.sh` keeps embedded
    copies in sync. Missing, corrupted or incompatible helpers fail closed and
    never count as a successful health check.
  - Core release archives now bundle `sbin/psiphon-probe` with a
    `PSIPHON_PROBE_SHA256` manifest entry. The installer verifies the archive
    SHA-256, manifest helper hash, staged copy and capability before
    activation; it snapshots a compatible helper for rollback/recovery.
  - Legacy `<0.4.3` transactions with no installed helper recover with an
    explicit "readiness unverified" warning; new-version recovery/rollback
    fails closed if its helper is unavailable. Both auth/relay logic and
    readiness remain compatible with `DPI_PROTECTION=experimental`.
- **Detailed readiness diagnostics & slow MIPS window:** failures now report
  `instance`, `stage`, `detail`, `supervisor_pid`, `client_pid`, `state`,
  `identity`, `generation`, `port`, `socket_inode`, `helper`, `helper_error`,
  `elapsed`, `samples` (no secrets/tokens); fast-fail on dead supervisor,
  `backoff`/`error`/`stopped` or non-empty `last_exit`; default 30s readiness
  window (`PSIPHON_READINESS_TIMEOUT_SEC` 5..300) with 3 stable samples,
  handling slow MIPS starts without hiding real service failures.
- **Full BusyBox/Entware compatibility audit:**
  - Removed remaining external `timeout(1)` usage from NDM scans (`bin/psiphon`,
    `uninstall.sh`, `sbin/psiphon-ndm`) in favor of portable background
    wait/TERM/KILL escalation; no `nc`/`timeout`/GNU `od` calls remain in
    production scripts.
  - Kept only BusyBox-compatible `od -b` for MIPS ELF byte detection, verified
    `df -Pk`, `tar -tzf/-tzvf/-xzf`, `mktemp`, `awk`, `sed`, `grep`, `tr`,
    `readlink`, `stat`, `/proc` and staging semantics; documented the minimal
    environment contract and full matrix in `docs/compatibility.md`.
  - Added `psiphon-probe` link lifecycle handling to install, CLI, init, fresh
    rollback/recovery and uninstall (including `--keep-config` pruning safety).
- **Release/test hardening:**
  - Added `tests/compat_gate.sh` static gate for forbidden GNU/desktop commands
    and legacy readiness bypasses; added `tests/test_v043_keenetic_compat.sh`
    (restricted PATH with `nc` only IP/PORT, no `timeout`, no GNU `od`/coreutils,
    reproduces v0.4.1/v0.4.2 failures, covers fresh install, every old-version
    upgrade, stuck `0.4.0 → 0.4.2` recovery, rollback, multi-instance, slow
    start, hung/invalid SOCKS5, missing/corrupt/incompatible helper, data/DPI
    preservation, no-WAN health check).
  - CI builds a static host probe helper for shell integration tests (Alpine
    full suite and BusyBox job) and adds a required `compat-keenetic` Alpine
    profile without GNU coreutils/findutils/diffutils/netcat-openbsd/timeout.
    `cmd/psiphon-probe` gains Go unit/race coverage for valid replies, EOF,
    short reads, refused/timeout/cancel, bad version, unsupported method and
    bounded helper execution.

### Documentation

- Added `docs/compatibility.md` (component/utility compatibility matrix,
  checks, issues, fixes, limitations and tests),
  `docs/upgrading-and-recovery.md` (upgrade/bootstrap/recovery procedures,
  damaged transaction repair), `.github/release-notes/v0.4.3.md`, updated
  README, DPI/hardware test docs, and v0.4.3 hardware test `T-27`.

### Known limitations

- Physical Netcraze NC-1812/AArch64 verification of v0.4.3 remains pending;
  CI/emulation results do not prove hardware compatibility.
- Keenetic/BusyBox builds that omit `tail -c` (standard Keenetic 1.38 includes
  `FANCY_TAIL`) are outside the supported contract.
- NDM Proxy remains experimental; physical NDM test is still required.

## 0.4.2 — 2026-12-29

Update reliability and native experimental DPI-protection release. Maintains
full backward compatibility with `v0.4.0`/`v0.4.1` settings, datastore, NDM
Proxy status, `schema_version=1` JSON/KV API, transactional updates/rollback,
and pinned upstream `psiphon-tunnel-core` `v2.0.44`.

### Fixed

- **BusyBox-compatible update/readiness checks (fixes `od: invalid option -- 'A'`):**
  - Replaced all GNU-only `od` invocations (`od -An -tx1`, `od -An -tu1 -j5 -N1`)
    in `install.sh` and `bin/psiphon` with `dd` + stock BusyBox-compatible
    `od -b` parsing plus availability/format validation; SOCKS5 readiness falls
    back to `ListeningSocksProxyPort` in `client.log` if no compatible `od` is
    available.
  - Fixed MIPS ELF endianness detection (`mipsel`/`mips`) under BusyBox `od`.
  - Fixed the v0.4.1 infinite-update loop: `socks5_greeting_ok` failed under
    BusyBox `od`, causing activation and rollback verification to fail and
    leaving an activating transaction that every retry recovered and re-failed.
  - Audited production scripts for GNU-only system utility options; `df -Pk`,
    `mktemp -d`, `awk`, `tar -tzf/-tzvf/-xzf`, `sha256sum` and other update-path
    utilities are BusyBox/Entware compatible.
  - Added regression suites for BusyBox `od` wrapper, real SOCKS5 checks,
    `v0.4.0`/`v0.4.1 → v0.4.2` updates, legacy `version=1` and stuck
    activating transaction recovery, corrupt archive, interrupted download,
    failed-activation retry, rollback, settings/datastore/autostart preservation
    and MIPS detection.

### Added

- **Experimental opt-in DPI protection (`DPI_PROTECTION=default|experimental`):**
  - New documented setting (`default` preserves upstream behavior; old
    `settings.conf` without the key reads as `default`), CLI `config set/schema`
    with `restart-service` effect and `restart_required` reporting, TUI
    `Settings → Proxy settings → DPI protection`, and installer flag
    `--dpi-protection` (rejected with `--update`).
  - Centralized profile in `sbin/psiphon-run` using only native
    `psiphon-tunnel-core` `v2.0.44` configuration fields: initial-connection
    `Fragmentor*` (1–2 KiB, 64–192 byte writes, 1–5 ms delays),
    `TLSFragmentClientHelloProbability=1.0`, TLS/Meek ClientHello padding
    128–512 bytes, OSSH padding 512–8192 bytes, and local diagnostic notices
    without network parameters. Leaves `LimitTunnelProtocols`,
    `InitialLimitTunnelProtocols`, `DisableTactics`, Replay and server Tactics
    untouched; server tactics retain override precedence.
  - Added safe status diagnostics (`protocol.dpi_protection`,
    `dpi_protection_active`, `dpi_restart_required`, `transport`, `is_replay`,
    `establish_sec`, `dial_attempts`, `dial_successes`, `dial_failures`,
    `reconnects`, `fragmentor_events`, `last_connect_error`) in plain/JSON/KV
    output and `doctor` guidance, with no raw diagnostic messages, IPs,
    hostnames, or tokens exposed.
  - Added `docs/dpi-protection.md` covering upstream parameter semantics,
    defaults, supported protocols, constraints, Tactics/Replay interaction,
    enable/disable/diagnostics, limitations (no guarantee against DPI/IP blocks),
    `v0.4.0`/`v0.4.1` update/bootstrap recovery, and hardware test procedure.

## 0.4.1 — 2026-12-27

Stabilization and security hardening release (PR #16) addressing all 80 findings
(`A-01`–`A-80`) from the `v0.4.0` (`fc2e470`) technical audit plus independent
code-review fixes (`B-01`–`B-07`) and pre-merge stabilization. Maintains full
backward compatibility with `v0.4.0` (`settings.conf`, `default` layout,
`schema_version=1` JSON/KV API, transactional `update`/`rollback`), adds no new
features, and keeps Keenetic NDM Proxy in `experimental` status pending real
hardware testing.

### Fixed

- **Process lifecycle, locks & PID safety (`A-11`, `A-27`, `A-37`–`A-39`, `A-56`, `A-57`, `A-75`):**
  - Replaced single-symlink lock gates in `sbin/psiphon-supervisor`, `sbin/psiphon-watchdogd`, and `sbin/psiphon-ndm` with Lamport bakery gates; switched `watchdogd` `LOCK_DIR` creation to atomic staging (`mkdir` -> `pid`/`start` -> `mv`) while failing closed on external incomplete lock directories.
  - Preserved `client.pid` and `client.pid.start` whenever a child or orphan client survives `SIGTERM`/`SIGKILL`, preventing duplicate client launches on consecutive supervisor starts; closed the `launch_client()` fork-to-PID-publish window via child-side pre-exec PID publication with parent lock verification, and added instance-scoped Linux `/proc` orphan recovery.
  - Enforced `proc_identity` re-verification before `SIGKILL`, monotonic uptime timers immune to wall-clock jumps, interruptible background sleeps in supervisor cleanup, clean `129`/`130`/`143` signal exits in check helpers and `psiphon-run`, and centralized `lib/proc.sh` synchronization via `tools/sync-proc.sh`.
- **Fail-closed uninstall & multi-instance isolation (`A-01`, `A-14`, `A-16`, `A-17`, `A-51`, `A-60`, `A-74`):**
  - Made CLI `psiphon uninstall` and standalone `uninstall.sh` fail closed **before removing any files** (for both normal uninstall and `--keep-config`) if any project process survives `SIGTERM`/`SIGKILL`, preserving binaries, configs, datastores, and PID records and printing surviving PIDs on stderr without false success.
  - Updated `uninstall --keep-config` (CLI and standalone) to pre-validate paths/symlinks and preserve `settings.conf` and `data/` for `default`, all named `instances/<name>/`, and archived `.saved-instances/<name>/` profiles.
  - Rejected package-wide `uninstall`/`remove`/`update`/`rollback` from `-i <instance>` context (`exit 2`), enforced atomic `instance create` staging, validated `PSIPHON_INSTANCE` and missing profiles, failed closed on `instance delete` stop errors, and archived `--keep-config` deleted instances outside the active registry.
- **Update, rollback, download & readiness integrity (`A-02`, `A-06`, `A-08`–`A-10`, `A-30`, `A-33`–`A-36`, `A-48`–`A-50`, `A-70`, `A-73`):**
  - Enforced `curl -q --proto '=https' --proto-redir '=https'` across installer/CLI downloads, verified `VERSION` (single-line + SHA-256 against `SHA256SUMS` while deferring temp-dir creation until past `already up to date`), rejected duplicate `SHA256SUMS` entries, required executable `opkg` with surfaced stderr, and updated `README.md` to verified download-then-run snippets (no pipe-to-sh).
  - Isolated transaction recovery, added settings snapshots on reinstall, persisted running-instance lists across updates/rollbacks, deferred settings reads safely, aligned `S99psiphon` autostart/recovery completeness, and added exact kernel socket-inode ownership + offline-safe RFC 1928 SOCKS5 greeting checks in both `install.sh` and `bin/psiphon`.
- **Configuration safety, ports & datastore isolation (`A-05`, `A-07`, `A-12`, `A-13`, `A-15`, `A-18`, `A-19`, `A-31`, `A-32`, `A-52`):**
  - Preserved literal backslashes in `set_setting` without `awk -v` expansion, prevented shell globbing on `REGION_POOL`, enforced cross-field validation (`SEEK_GL_RU` vs AI profiles, `--region` clearing stale `REGION_POOL`, `--seek-gl-ru` removing only `RU`), enforced cross-instance and live listener port checks, and fixed named-instance datastore wipe and denied-pool guards.
- **Watchdog 2.0, service checks, `psiphon-probe` & privacy (`A-20`, `A-21`, `A-26`, `A-28`, `A-29`, `A-40`–`A-47`, `A-54`, `A-55`, `A-58`, `A-59`, `A-61`, `A-71`, `A-72`, `A-79`):**
  - Serialized `psiphon-watchdogd --once`, enforced disabled/mode guards, gated `STABLE_CHECK_INTERVAL_SEC` freshness expansion strictly to active stable mode, failed closed on daemon state persistence, and added config-hash + generation invalidation for cached service verdicts.
  - Sanitized proxy environment variables in check helpers, redacted sensitive custom-check secrets/URLs in diagnostic reports, bounded trace probes, enforced Entware `PATH`, forwarded `--stalled-check` to `psiphon-probe`, added curl fallback for YouTube captcha/comments, enforced response-body/redirect limits (2 MiB Gemini cap) and PSL cookie jar in `cmd/psiphon-probe`, and validated Gemini tokens.
- **Keenetic NDM Proxy (`experimental`, `A-03`, `A-04`, `A-22`–`A-25`, `A-53`, `A-62`, `A-63`):**
  - Enforced fail-closed `ndmc` running-config scans with bounded timeouts, exact `psiphon-keenetic (<instance>)` slot ownership matching, `--yes` confirmation, serialized setup/remove via Lamport bakery lock, strict `system configuration save` verification, persisted `ndm.interface` markers, live `ndmc` legacy-binding detection during `uninstall` and `instance delete`, and safe bare `psiphon-ndm` default to `status`.
  - Remains marked `experimental` pending physical Keenetic/Netcraze router verification.
- **Resources, USB wear & CI reproducibility (`A-64`–`A-70`, `A-76`–`A-78`, `A-80`):**
  - Summed real `GOMEMLIMIT` budgets, serialized concurrent log rotation, avoided redundant `/opt` JSON rewrites and hardened tmpfs→USB `psiphon.config` publication with `chmod 600` fail-closed + `cmp -s` + `sync`.
  - Enforced mandatory core and probe `.sha256` verification, strict 11-entry `SHA256SUMS` validation in PR `package` and `release` jobs, isolated `GOCACHE` reproducibility rebuilds, strict `govulncheck` output/exit verification, dead-code removal, and unified `tests/run.sh` wrapper.
  - Added Netcraze Ultra NC-1812 hardware field-test guide (`docs/hardware-field-test-nc1812.md`, scenarios `T-01`–`T-25`).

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
