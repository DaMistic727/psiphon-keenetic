# Downstream security patch for pinned psiphon-tunnel-core v2.0.44

This repository keeps the upstream Psiphon source release **pinned** at:

- Tag: `v2.0.44`
- Commit SHA: `97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21`

The downstream patch `patches/upstream-v2.0.44-security.patch` updates only
Go module metadata and vendored dependency sources. It does **not** switch to
upstream `master` and does not modify Psiphon application source code.

- Patch size: 117 files changed (74 modified, 29 renames, 13 new files and
  1 deletion), 3725 insertions, 1868 deletions.
- Patch SHA-256:
  `81ded7494d73e06d75b7898a6c266ecfc712f0a09d4e61a39e0e1ef25db7367c`
  (also stored in `patches/upstream-v2.0.44-security.patch.sha256`).
- Touched paths: only `go.mod`, `go.sum`, and `vendor/**`.

## What changes

`go.mod`:

| Change | From | To |
| --- | --- | --- |
| Go toolchain | `go1.26.10` | `go1.26.12` |
| `github.com/pion/dtls/v3` | `v3.1.5` | `v3.1.14` |
| `golang.org/x/net` | `v0.62.0` | `v0.64.0` |
| `golang.org/x/crypto` | `v0.58.0` | `v0.60.0` |
| `golang.org/x/sync` | `v0.24.0` | `v0.25.0` |
| `golang.org/x/sys` | `v0.49.0` | `v0.50.0` |
| `golang.org/x/term` | `v0.47.0` | `v0.48.0` |
| `golang.org/x/text` | `v0.43.0` | `v0.44.0` |
| `golang.org/x/mod` | `v0.41.0` | `v0.42.0` |
| `golang.org/x/tools` | `v0.51.0` | `v0.52.0` |
| `github.com/stretchr/testify` | `v1.11.1` | `v1.12.1` |
| `github.com/pion/transport/v5` | absent | `v5.0.0` |
| `go.yaml.in/yaml/v3` | absent | `v3.0.5` |
| `github.com/davecgh/go-spew` | `v1.1.1` | removed |
| `github.com/pmezard/go-difflib` | `v1.0.0` | removed |
| `gopkg.in/yaml.v3` | `v3.0.1` | removed (replaced by `go.yaml.in/yaml/v3`) |

The remaining changes in `go.sum` and `vendor/**` are the deterministic output
of `go mod tidy` + `go mod vendor` with Go `1.26.12` for the minimal MVS
closure above. Removed vendored packages are either replaced by their new
module paths (`testify` internal packages / YAML v3) or no longer imported
(`go-spew`, `go-difflib`, `pion/transport/v4/netctx`).

## Vulnerabilities addressed

With the pinned `v2.0.44` tree and its Go `1.26.10` toolchain,
`govulncheck v1.1.4 -mode=source` on `ConsoleClient` reports 10 reachable
entries: GO-2026-7069/7068/7066/7057/7056/7040
(`github.com/pion/dtls/v3 v3.1.5`), GO-2026-7051/7052
(`golang.org/x/net v0.62.0` and stdlib), and stdlib-only GO-2026-7049/6859.
After applying this patch and building with Go `1.26.12`, `govulncheck
v1.1.4 -mode=source` reports `No vulnerabilities found` (exit 0). Details and
the GO/NO-GO analysis are in `V0.1.3_REPORT.md`.

## License review

The patch adds or updates source under the following licenses; every touched
module keeps its license file in `vendor/` and the repository retains upstream
licenses:

| Module | License | License file checked by the applier |
| --- | --- | --- |
| `github.com/pion/dtls/v3 v3.1.14` | MIT | `vendor/github.com/pion/dtls/v3/LICENSE` |
| `github.com/pion/transport/v5 v5.0.0` | MIT | `vendor/github.com/pion/transport/v5/LICENSE` |
| `github.com/stretchr/testify v1.12.1` | MIT | `vendor/github.com/stretchr/testify/LICENSE` |
| `go.yaml.in/yaml/v3 v3.0.5` | MIT / Apache-2.0 | `vendor/go.yaml.in/yaml/v3/LICENSE` |
| `golang.org/x/net v0.64.0` | BSD-3-Clause | `vendor/golang.org/x/net/LICENSE` |
| `golang.org/x/crypto v0.60.0` | BSD-3-Clause | `vendor/golang.org/x/crypto/LICENSE` |
| `golang.org/x/sys v0.50.0` | BSD-3-Clause | `vendor/golang.org/x/sys/LICENSE` |
| `golang.org/x/term v0.48.0` | BSD-3-Clause | `vendor/golang.org/x/term/LICENSE` |
| `golang.org/x/text v0.44.0` | BSD-3-Clause | `vendor/golang.org/x/text/LICENSE` |
| `golang.org/x/sync v0.25.0` | BSD-3-Clause | `vendor/golang.org/x/sync/LICENSE` |
| `golang.org/x/mod v0.42.0` | BSD-3-Clause | `vendor/golang.org/x/mod/LICENSE` |
| `golang.org/x/tools v0.52.0` | BSD-3-Clause | `vendor/golang.org/x/tools/LICENSE` |

The applier script checks that all files above are present and contain the
expected license family. No GPL/LGPL or source-available-only dependency is
introduced by the patch.

## Verification and reproducibility

The patch is applied by `scripts/apply-upstream-patch.sh <upstream> <project>`,
which verifies:

1. the upstream checkout is a clean git tree at
   `97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21` (`v2.0.44`);
2. the patch SHA-256 matches the pinned checklist value in the script and in
   `upstream-v2.0.44-security.patch.sha256`;
3. `git apply --check` succeeds and only `go.mod`, `go.sum`, `vendor/**`
   change;
4. `go.mod`, `vendor/modules.txt`, required vendored sources and license files
   match the expected patched versions.

Local/CI verification commands:

```sh
sha256sum -c patches/upstream-v2.0.44-security.patch.sha256
sh scripts/apply-upstream-patch.sh /path/to/psiphon-tunnel-core /path/to/project
cd /path/to/psiphon-tunnel-core/ConsoleClient
GOTOOLCHAIN=local CGO_ENABLED=0 GOOS=linux GOARCH=arm64 \
  go build -mod=vendor -trimpath -tags netgo -buildvcs=false \
  -ldflags '-s -w ...' -o /tmp/psiphon-core .
govulncheck -mode=source .
```

- CI verifies the patch checksum, applies it to a fresh pinned checkout, runs
  `govulncheck` (must be exit 0 with `No vulnerabilities found`), builds every
  target (`aarch64`, `armv7`, `mipsel`, `mips`) twice with identical flags and
  requires byte-identical binaries, checks embedded module versions with
  `go version -m`, and runs QEMU smoke tests for all four architectures.
- Release manifests record `GO_VERSION=1.26.12`, `DOWNSTREAM_PATCH_FILE`,
  `DOWNSTREAM_PATCH_SHA256`, `PION_DTLS_V3=v3.1.14`,
  `GOLANG_X_NET=v0.64.0`, while `UPSTREAM_TAG=v2.0.44` and
  `UPSTREAM_SHA=97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21` remain unchanged.
- Release archives remain deterministic (`tar --sort=name`, fixed
  `SOURCE_DATE_EPOCH` mtimes, `gzip -n -9`), and GitHub provenance
  attestations cover the published artifacts.

To roll back, discard the applied upstream working tree or run
`git apply -R patches/upstream-v2.0.44-security.patch`; no upstream commit or
branch is moved.
