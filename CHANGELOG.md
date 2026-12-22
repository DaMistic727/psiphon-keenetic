# Changelog

All notable changes to `psiphon-keenetic` are documented in this file.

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
