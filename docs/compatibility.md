# Keenetic/Netcraze compatibility contract and audit matrix (v0.4.3)

This document defines the **minimal supported runtime contract** for
`psiphon-keenetic`, records every shell/external-command compatibility issue
found during the v0.4.3 audit, and maps each area to regression tests. It
describes **emulated/CI verification** only; physical Netcraze NC-1812
validation remains a separate manual step.

## Minimal supported environment

- KeeneticOS/NetcrazeOS with Entware installed under `/opt` and writable
  `/opt` (>= 50 MB free) plus writable `/tmp` tmpfs (>= 20 MB free).
- POSIX `sh` / stock BusyBox `ash` (validated against BusyBox 1.38 style
  build: builtin shell, minimal applets, no GNU coreutils, no systemd/GUI).
- Stock BusyBox applets used by the project:
  `awk` (POSIX subset), `basename`, `cat`, `chmod`, `cmp`, `cp`, `cut`,
  `date` (`+%s`, `+FORMAT`), `dd` (only ELF byte 5 for MIPS endianness),
  `df -Pk`, `dirname`, `env`, `expr`, `grep` (`-E/-F/-q/-x/-v/-c`),
  `head` (`-n/-c`), `id`, `ln`, `ls`, `mkdir`, `mktemp`, `mv`, `od -b`
  (only legacy BusyBox-compatible format; **never** `-A/-t/-j/-N`),
  `ps` (fallback only; `/proc` is primary on Keenetic),
  `readlink` (plain symlink read, no `-f`), `rm`, `sed` (basic BRE only),
  `sh`/`ash`, `sleep`, `sort`, `stat -c` (with BSD fallback for dev),
  `sync`, `tail` (`-n/-c`), `tar -tzf/-tzvf/-xzf` (BusyBox tar with explicit
  `-z`), `tee`, `tr` (no locale assumptions; `LC_ALL=C` where needed),
  `uname`, `uniq`, `wc`, `xargs` (no GNU-only `-r`), `zcat`.
- Entware packages actually required: `curl` (HTTPS with
  `--proto/--proto-redir/--connect-timeout/--max-time/--retry/--retry-delay/--retry-connrefused`),
  `ca-certificates`, `opkg`, and a SHA-256 implementation
  (`sha256sum` from BusyBox/Entware, or `openssl dgst -sha256`; `shasum`
  is also accepted when present).
- **Bundled helper:** every core release archive now ships
  `sbin/psiphon-probe` (static Go, all four architectures) with the
  `ops=socks5-check-v1` capability. It is the single implementation of the
  local RFC 1928 SOCKS5 method-negotiation readiness check. Bundling the
  verified helper adds ~3.1–3.4 MB compressed per architecture and avoids any
  extra download or package during bootstrap/rollback. The separate
  `psiphon-probe-<ver>-<arch>.tar.gz` optional asset remains published for
  backward compatibility; alternative/manual probe binaries must advertise
  `ops=socks5-check-v1` or readiness fails closed.
- On Linux/Keenetic, `/proc/<pid>/{stat,cmdline,fd}`, `/proc/net/tcp`,
  `/proc/net/tcp6`, `/proc/uptime` are used. `proc_identity` and listener
  ownership checks rely on `/proc` for precise PID/start-token and socket
  inode verification.

### Explicitly not required / forbidden

- No GNU coreutils, `findutils`, `netcat-openbsd`/full `nc`, `timeout`,
  `jq`, `flock`, `pgrep`, `pidof`, `ss`, `netstat`, `realpath`,
  `readlink -f`, `sed -i`, GNU `od` flags, or desktop-only BusyBox options.
- No `curl ... | sh`; downloads are verified by SHA-256 and executed from a
  private `0700` temporary directory.
- No global `PATH` mutation, no replacement of Keenetic system binaries and
  no additional packages installed for SOCKS5 health checks.
- NDM integration remains optional/experimental and only uses `/usr/bin/ndmc`,
  `/bin/ndmc` or `/opt/bin/ndmc` if present.

## Architecture policy (in order)

1. POSIX shell and portable operations for control flow, files and state.
2. Minimal stock BusyBox capabilities already listed above.
3. Existing Go helper (`cmd/psiphon-probe`) for protocol/network operations
   that are fragile in shell (SOCKS5 handshake, deadlines, binary replies).
4. Additional external dependencies only where technically unavoidable
   (`curl` for HTTPS/update and `opkg` for Entware prerequisite bootstrap).

Fragile fallback chains are avoided: the old `nc -w`/`timeout`/`od`/`dd`
SOCKS5 check and its log-only fallback were removed, not patched with more
fallbacks.

## Compatibility matrix

Legend: **BB** = stock default BusyBox build (as on Keenetic 1.38), **No** =
not compatible/absent without the v0.4.3 fix.

| Component | External utility / capability | Needed capabilities | Stock BB compatibility | Issue found | Fix in v0.4.3 | Remaining limitation | Regression tests |
|---|---|---|---|---|---|---|---|
| `install.sh`, `bin/psiphon` SOCKS5 readiness | `sbin/psiphon-probe --mode socks5 --kv` (Go stdlib `net`) | Loopback TCP connect, RFC 1928 greeting/reply, one absolute deadline, structured stage/reason | **Yes** (no shell network tool needed) | v0.4.2 used `nc -w 2`, `timeout`, `od -b`, `dd`, and log parsing; Keenetic `nc` only accepts `NC IP PORT` and `timeout` is absent, causing false-negative activation/rollback and stuck `activating` transaction | New Go RFC 1928 check in `cmd/psiphon-probe` (`ops=socks5-check-v1`), strict deadlines, structured JSON/KV errors, outer shell watchdog, no `nc/timeout/od/dd` dependency; helper bundled in core archive with manifest SHA-256 verification; missing/incompatible/corrupt helper fails closed | Separate manual probe must provide capability token; check is local method negotiation only (no upstream CONNECT/WAN) | `go test -race ./...` (`socks5check_test.go`), `tests/test_v043_keenetic_compat.sh`, `tests/test_p3_update.sh`, `tests/test_v042_update_compat.sh`, `tests/test_audit_upgrade_readiness.sh` |
| `install.sh` / `bin/psiphon` readiness diagnostics | `/proc`, `awk`, `sed`, `tr`, `date`, `readlink`, `stat` | PID/start-token, supervisor state, generation, socket inode ownership, deadline | Yes | Generic `service did not become viable` hid root cause; `ps -o` fallback was Linux-secondary | Detailed one-line failure with `stage`, `detail`, PIDs, state, identity, generation, port, socket inode, helper/error, elapsed/samples; fast-fail on dead/backoff/error/last_exit; 30s default window (`PSIPHON_READINESS_TIMEOUT_SEC` 5..300) for slow MIPS, still requiring 3 stable samples | Window is bounded; `ps` only fallback when `/proc` absent (not Keenetic) | `tests/test_v043_keenetic_compat.sh` (failed activation, hung/invalid replies, slow start), `tests/test_audit_upgrade_readiness.sh` |
| `install.sh` archive checksum/extract | `curl`, `sha256sum`/`openssl`, `tar -tzf/-tzvf/-xzf`, `mktemp`, `awk`, `tr`, `wc`, `sed` | HTTPS-only proto/redir, single-line VERSION, safe archive layout, regular files only | Yes (verified minimalist BusyBox tar CI without `FEATURE_TAR_AUTODETECT`) | v0.4.1 GNU `od -A/-t/-j/-N`; no helper integrity check; manifest verification incomplete for bundled helper | Explicit `-z` on all tar calls, BusyBox-compatible `od -b` only for MIPS ELF byte, reject symlink/hardlink/FIFO/traversal, require `sbin/psiphon-probe` + `PSIPHON_PROBE_SHA256` manifest hash and executable capability check | `sha256sum`/`openssl` must exist (Entware/BusyBox); `curl` flags require Entware curl (modern) | `tests/test_v021_busybox.sh`, `tests/test_v013_installer.sh`, `tests/test_v043_keenetic_compat.sh`, `tests/test_audit_download_install.sh` |
| `install.sh` MIPS detection | `dd bs=1 skip=5 count=1`, `od -b`, `awk` | Read ELF `EI_DATA` byte | Yes (`od -b` legacy output parsed by awk) | v0.4.1 used `od -An -tu1 -j5 -N1` (fails on Keenetic BusyBox) | Uses only `dd`/`od -b`; tested with BusyBox od wrapper and both ELF endian values | MIPS routers still emulated via QEMU only pending hardware run | `tests/test_v042_update_compat.sh`, `tests/test_p3_arch.sh` |
| Transaction recovery / rollback (`install.sh`, `bin/psiphon`, `S99psiphon`) | shell, `mv`, `rm`, `sync`, `readlink`, `/proc`, helper probe | Restore pointer/links/backup/settings snapshot, preserve data/instances/autostart, restart only previously running units | Yes with helper | v0.4.2 rollback reused broken `nc`/`timeout` check, causing `update failed; rollback failed`; missing helper could have been treated as pass in legacy design | Recovery snapshots compatible helper before deleting target version; uses old version helper when present for rollback; legacy `<0.4.3` transactions with no helper explicitly warn that SOCKS readiness is unverified instead of claiming pass; new refs fail closed if helper missing; new-version manifest requirement enforced on recovery; errors leave transaction/snapshot intact and do not print success | Old `<0.4.3` installed binaries still have old CLI/init logic after a rollback; direct v0.4.3 `install.sh` is the bootstrap path | `tests/test_v043_keenetic_compat.sh` (stuck 0.4.0→0.4.2, failed activation, broken-target rollback, helper integrity), `tests/test_v013_transactions.sh`, `tests/test_audit_transactions.sh`, `tests/test_p3_activation_fail.sh` |
| `bin/psiphon` CLI backend / TUI | shell builtins, `awk`, `sed`, `grep`, `tr`, `cut`, `head`, `tail`, `stty` (optional), `date`, `mktemp` | Data-only settings parsing, local status, update/rollback, reports | Yes | Same SOCKS readiness and diagnostics issues; no jq/flock/realpath | Uses shared embedded health helper block; structured errors; no new external deps; report/export publication kept BusyBox `-T` compatible | TUI requires TTY; non-interactive mode works headless; no GUI dependency | `tests/test_p0_xray_export.sh`, `tests/test_v020_backend.sh`, `tests/test_v020_tui_*.sh`, `tests/test_v043_keenetic_compat.sh` |
| `lib/report.sh`, export paths | `link` or `ln -T`, `mv -T`/`-h`, `mktemp`, `chmod`, `awk` | Exact-path no-clobber/atomic report publication | Yes (BusyBox `ln -T`/`mv -T` available; host/BSD fallback covered) | Audit checked `report_publish_link`/`report_publish_force`; no GNU-only dependency after existing abstraction; no change required | Kept existing tested implementation; fail-closed if no `link`/`ln -T` | Older BusyBox builds without `-T`/`link` fail closed rather than following symlinks | `tests/test_v020_backend.sh` (TOCTOU/publication), full Alpine suite |
| `sbin/psiphon-run` config render/publish | `awk` (`ENVIRON`, `index`, `sub`), `grep`, `cmp`, `stat -c`, `mktemp`, `chmod`, `mv`, `sync` | JSON template rendering, mode 600, tmpfs→USB safe publish | Yes (BusyBox `stat -c`, `mktemp`, `awk`; `cmp` optional) | Audit found no GNU-only flags; `stat -f` only fallback for non-BusyBox hosts | Unchanged behavior; documented contract; tests assert identical config avoids rewrite | Requires `cmp` for strict staged verification; BusyBox provides it | `tests/test_audit_resources.sh`, `tests/test_v042_dpi.sh` |
| `sbin/psiphon-supervisor`, `watchdog`, `watchdogd` | `/proc`, `sed`, `awk`, `tr`, `grep`, `tail -c`, `wc -c`, `ln -s`, `sleep N & wait`, `date +%s`, `kill` | Child restart/backoff, log rotation `tail -c` + truncate, PID identity, rotating locks | Yes with standard BusyBox `FANCY_TAIL` (`tail -c`); no GNU extensions | No `timeout`/`nc`/`od` use; background-sleep pattern already enforced; audit re-checked option flags | Preserved; `ps -o` only fallback outside `/proc`; no new dependencies | BusyBox built without `-c` tail support is not a target (Keenetic 1.38 supports it); `ps` fallback less precise on non-procfs systems | `tests/test_static.sh`, `tests/test_watchdog_*.sh`, `tests/test_watchdogd.sh`, `tests/test_v013_logs.sh` |
| Service check helpers (`psiphon-check-*`) & watchdog network checks | Entware `curl`, `awk`, `grep`, `mktemp`, `tr` | `--socks5-hostname`, `--noproxy`, `--proto =https`, `--connect-timeout`, `--max-time`, `--max-filesize`, `-w`, `-b`, `--stalled-check` forwarding | Yes with Entware curl (not BusyBox wget); pure shell POSIX/ash | No `nc`/`jq`; proxy env sanitized; option audit found no BusyBox incompatibility | Unchanged; optional `psiphon-probe` fallback remains but bundled helper is always present in core archive | Requires Entware `curl` with `--socks5-hostname` and `--proto`; older Entware curl may lack some options | `tests/test_p1_service_checks.sh`, `tests/test_p2_probe.sh`, `tests/test_audit_probe_parity.sh` |
| `sbin/psiphon-ndm`, CLI/uninstall NDM scan | `ndmc`, `/proc`, shell background waiter + `kill` | Bounded command execution without `timeout(1)` | Yes (falls back to shell watchdog when `timeout` absent) | `timeout` dependency branch and `psiphon-ndm` detection (`timeout -k`) were removed for uniform behavior; no reliance on `timeout` at all | All three call sites use a portable background process + PID/identity wait + TERM/KILL escalation | NDM itself remains experimental/optional; `ndmc` CLI semantics device-specific | `tests/test_audit_ndm_ownership.sh`, `tests/test_audit_ndm_transactions.sh`, `tests/test_p2_ndm_proxy.sh`, `tests/compat_gate.sh` |
| `uninstall.sh` / CLI uninstall | shell, `/proc`, `awk`, `sed`, `grep`, `tr`, `readlink`, `mktemp`, `sha256sum` (not needed for uninstall) | Fail-closed stop, remove package files including bundled `psiphon-probe`, preserve profiles with `--keep-config` | Yes | No GNU-only options found beyond shared helpers; `timeout` NDM branch removed; must remove new helper link/file | Added `psiphon-probe` to install/uninstall/fresh-recovery link cleanup; fail-closed behavior preserved | Same `/proc` identity limitation on non-Linux dev hosts only | `tests/test_v012_uninstall.sh`, `tests/test_p3_uninstall.sh`, `tests/test_audit_p0_uninstall.sh` |
| Job tools (`scripts/apply-upstream-patch.sh`, `tools/sync-*.sh`) | `git`, `sha256sum`, `awk`, `grep`, `mktemp`, `cmp` | Build-time/source tree synchronization only (not router runtime) | N/A on router (CI/dev only) | No runtime impact | Added `tools/sync-health.sh --check`; kept existing sync tools | CI/developer tooling may assume Linux/GNU-like CI image | `tests/test_static.sh`, `tests/test_v013_workflow.sh` |

## Recovery and damaged transaction behavior

- Never delete `/opt/lib/psiphon/.transaction` blindly: it records `from/to`,
  backup directory, running state and whether settings were snapshotted.
  - Prefer running a verified v0.4.3 `install.sh --update --version 0.4.3`
    (bootstrap command in `docs/upgrading-and-recovery.md`): it recovers the
    previous version first, then updates.
  - `psiphon start` / `psiphon rollback` / standalone `S99psiphon start` also
    attempt recovery, but old `<0.4.3` binaries cannot be fixed in place;
    use the v0.4.3 installer for field recovery.
- Detailed recovery steps, backup/restore commands and the legacy
  `0.4.0 → 0.4.2` stuck-state bootstrap are documented in
  `docs/upgrading-and-recovery.md`.
- A recovered legacy `<0.4.3` service without any compatible helper is
  explicitly reported as **readiness unverified**, never as a successful
  SOCKS5 health check. New-generation services require the bundled helper and
  fail closed when it is missing, incompatible or corrupted.

## Physical-device status

CI checks (emulated/containerized) and local tests do **not** prove hardware
compatibility. Physical Netcraze NC-1812 verification of v0.4.3, especially
`v0.4.2 → v0.4.3` and recovery from the field `0.4.0 → 0.4.2` activating
transaction, must be performed on the router after publication (see
`docs/hardware-field-test-nc1812.md`, T-27).
