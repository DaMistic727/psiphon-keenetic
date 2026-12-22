# Security Policy

## Supported versions

| Version | Status |
| --- | --- |
| 0.2.0 | Supported |
| 0.1.3 | Supported (previous release; upgrade to 0.2.0 recommended) |
| 0.1.2 and older | No longer supported; upgrade to 0.2.0 |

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
- CI pins upstream `psiphon-tunnel-core` commit
  `97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21` (`v2.0.44`) and all GitHub
  Actions to full commit SHAs, verifies and applies the pinned downstream
  security patch, requires `govulncheck` to report no vulnerabilities,
  rebuilds every binary to verify reproducibility, publishes immutable
  releases without `--clobber`, uses minimal permissions and requests GitHub
  build provenance attestations for release artifacts.

## Downstream security patch and third-party advisories

Pinned upstream `psiphon-tunnel-core v2.0.44` with its original toolchain
reported Go advisories (GO-2026-7069/7068/7066/7057/7056/7040 in
`github.com/pion/dtls/v3`, GO-2026-7051/7052 in `golang.org/x/net`/stdlib and
GO-2026-7049/6859 in stdlib). This release carries a verifiable downstream
patch limited to `go.mod`, `go.sum` and `vendor/**` over the unchanged
pinned upstream commit:

- Go `1.26.12`;
- `github.com/pion/dtls/v3 v3.1.14` and `golang.org/x/net v0.64.0` with the
  minimal MVS closure;
- patch SHA-256
  `81ded7494d73e06d75b7898a6c266ecfc712f0a09d4e61a39e0e1ef25db7367c`;
- `govulncheck v1.1.4 -mode=source` on the patched ConsoleClient reports
  `No vulnerabilities found` (exit 0).

All changes, license checks and verification steps are documented in
`patches/UPSTREAM_PATCH.md`; the applier script verifies the pinned upstream
SHA, patch checksum, touched paths, module versions and vendored licenses
before building. Release provenance, manifests (including patch SHA and
dependency versions) and SHA-256 sums allow operators to verify the exact
artifacts. Switching to unreleased upstream `master` remains a NO-GO; the
patch must be re-verified or rebased for any future upstream release.
