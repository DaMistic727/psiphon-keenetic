# Security Policy

## Supported versions

| Version | Status |
| --- | --- |
| 0.1.3 | Supported (security fixes for the 0.1.x lifecycle release) |
| 0.1.2 and older | No longer supported; upgrade to 0.1.3 |

## Reporting a vulnerability

Report security issues privately through GitHub Security Advisories:
<https://github.com/DaMistic727/psiphon-keenetic/security/advisories/new>

Please do not open a public issue for an exploitable vulnerability before a
fix or mitigation is coordinated. Include:

- affected version (`psiphon version`) and architecture;
- router / Entware details;
- reproduction steps and impact;
- relevant sanitized logs or `psiphon doctor` output (remove credentials,
  public IPs or other sensitive data).

We aim to acknowledge reports within 7 days.

## Security model and controls

- The local proxy listens on loopback only (`127.0.0.1`); the service does
  not modify iptables/nftables, routing or NDM.
- `settings.conf` is parsed as data only (never sourced/evaluated); file mode
  is `0600`; the datastore directory is `0700`.
- Installer/updater downloads use TLS verification (no `-k`/`--insecure`),
  bounded timeouts/retries, SHA-256 verification against `SHA256SUMS`, safe
  archive member validation and unique `0700` temporary directories.
- Installed versions are activated transactionally with atomic pointer/symlink
  updates, `sync`, one retained previous version, automatic rollback and
  recovery of interrupted transactions.
- Process management validates exact argv ownership and process start-time
  tokens to avoid PID reuse and killing unrelated processes.
- Mutating operations are serialized by a stale-safe operation lock; children
  may only re-enter with the verified live lock token.
- CI pins upstream `psiphon-tunnel-core` and all GitHub Actions to full commit
  SHAs, verifies reproducible archives, publishes immutable releases without
  `--clobber`, uses minimal permissions, runs `govulncheck` and requests
  GitHub build provenance attestations for release artifacts.

## Known third-party advisories

`govulncheck` against pinned upstream `psiphon-tunnel-core` v2.0.44 currently
reports 10 advisories with the upstream-pinned Go 1.26.10 toolchain: six in
`github.com/pion/dtls/v3` (reachable through the inproxy/WebRTC path, inactive
in the default SOCKS configuration), GO-2026-7051/7052 in `golang.org/x/net`
(also affecting stdlib), and two stdlib-only `net/http` entries. With Go
1.26.12 the two stdlib-only entries and stdlib parts of 7051/7052 are fixed,
leaving 8 module advisories until dependencies are updated. All are
documented in `V0.1.3_REPORT.md`, together with a separate GO/NO-GO and local
build evidence for a minimal controlled patch (Go 1.26.12, `pion/dtls/v3`
v3.1.14, `golang.org/x/net` v0.64.0; patched scan: no vulnerabilities).
Upstream v2.0.44 remains pinned in this release; the patch requires separate
review, and switching to unreleased `master` is a NO-GO. Release provenance
and SHA-256 sums allow operators to verify the exact artifacts built from the
pinned revision.
