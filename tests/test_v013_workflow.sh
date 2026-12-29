#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2016  # literal grep patterns
# Coverage (v0.1.3 P1.6/P2): workflow supply-chain pins, immutable release,
# provenance permissions, reproducible build inputs, govulncheck job,
# documentation/release metadata presence and TLS verification flags.
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

WF="$REPO_DIR/.github/workflows/build-psiphon.yml"

printf '\n--- GitHub Actions are pinned to full commit SHAs ---\n'
_bad_uses=""
_total_uses=0
while IFS= read -r _line || [ -n "$_line" ]; do
    case "$_line" in
        *uses:*)
            _total_uses=$((_total_uses + 1))
            _ref=${_line#*uses:}
            _ref=$(printf '%s\n' "$_ref" | awk '{print $1}')
            case "$_ref" in
                *@[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
                *) _bad_uses="$_bad_uses $_ref" ;;
            esac
            ;;
    esac
done < "$WF"
assert_eq "workflow has pinned actions" "" "$_bad_uses"
assert_num_ge "workflow action uses scanned" "$_total_uses" 6

printf '\n--- upstream, reproducibility and immutable release policy ---\n'
assert_file_contains "pinned upstream tag v2.0.44" "$WF" "DEFAULT_UPSTREAM_TAG: v2.0.44"
assert_file_contains "pinned upstream full SHA" "$WF" \
    "DEFAULT_UPSTREAM_SHA: 97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21"
assert_file_contains "resolve verifies pinned SHA" "$WF" \
    "Pinned upstream tag"
assert_file_contains "build checks out resolved SHA" "$WF" \
    "needs.resolve.outputs.upstream_sha"
assert_file_contains "build checks resolved SHA on disk" "$WF" \
    "Checked out upstream commit does not match pinned"
assert_file_contains "manifest includes UPSTREAM_SHA" "$WF" \
    "UPSTREAM_SHA=\${UPSTREAM_SHA}"
assert_file_contains "manifest includes GO_VERSION" "$WF" \
    "GO_VERSION=\${GO_VERSION}"
assert_file_contains "manifest includes BUILD_DATE" "$WF" \
    "BUILD_DATE=\${build_date}"
assert_file_contains "manifest includes SOURCE_DATE_EPOCH" "$WF" \
    "SOURCE_DATE_EPOCH=\${SOURCE_DATE_EPOCH}"
assert_file_contains "reproducible tar mtime" "$WF" 'tar --sort=name --mtime="@${SOURCE_DATE_EPOCH}"'
assert_file_contains "reproducible gzip no timestamp" "$WF" "gzip -n -9"
assert_file_not_contains "release never uses --clobber" "$WF" "--clobber"
assert_file_contains "release refuses overwriting existing release" "$WF" \
    "refusing to overwrite immutable release assets"
assert_file_contains "release job waits for security audit" "$WF" \
    "needs: [resolve, build, package, tests, tests-busybox, compat-keenetic, security]"
assert_file_contains "release job waits for BusyBox tar compatibility" "$WF" \
    "needs: [resolve, build, package, tests, tests-busybox, compat-keenetic, security]"
assert_file_contains "Keenetic minimal compatibility CI job present" "$WF" "compat-keenetic:"
assert_file_contains "Keenetic compatibility job runs restricted-profile test" "$WF" \
    "ash tests/test_v043_keenetic_compat.sh"
assert_file_contains "Keenetic compatibility job requires stock BusyBox profile" "$WF" \
    "PSIPHON_REQUIRE_KEENETIC_BUSYBOX=1"
assert_file_contains "Keenetic compatibility job runs static gate" "$WF" \
    "sh tests/compat_gate.sh"
assert_file_contains "archive job validates probe manifest hash" "$WF" \
    "PSIPHON_PROBE_SHA256=\${probe_sha256}"
assert_file_contains "separate BusyBox tar CI job present" "$WF" "tests-busybox:"
assert_file_contains "BusyBox tar CI job requires stock BusyBox tar" "$WF" \
    "-e PSIPHON_REQUIRE_BUSYBOX_TAR=1"
assert_file_contains "BusyBox tar CI job forbids GNU tar package" "$WF" \
    "apk info -e tar"
assert_file_contains "BusyBox tar CI job resolves tar to BusyBox" "$WF" \
    "resolved_tar"
assert_file_contains "BusyBox tar CI job verifies BusyBox tar help" "$WF" \
    "tar is not BusyBox tar"
assert_file_contains "BusyBox tar CI job runs regression test" "$WF" \
    "ash tests/test_v021_busybox.sh"
assert_file_contains "BusyBox CI job requires stock BusyBox od" "$WF" \
    "-e PSIPHON_REQUIRE_BUSYBOX_OD=1"
assert_file_contains "BusyBox CI job runs update compatibility test" "$WF" \
    "ash tests/test_v042_update_compat.sh"
assert_file_contains "BusyBox tar CI job checks installer suites" "$WF" \
    "ash tests/test_p3_install.sh"
assert_file_contains "release job reads versioned release notes" "$WF" \
    '.github/release-notes/v${PACKAGE_VERSION}.md'
assert_file_contains "release job uses notes file" "$WF" "--notes-file"
assert_file_contains "release job derives title from notes heading" "$WF" \
    "release_title"

printf '\n--- provenance permissions and vulnerability audit ---\n'
assert_file_contains "attest action present" "$WF" "actions/attest-build-provenance@"
assert_file_contains "package job id-token permission" "$WF" "id-token: write"
assert_file_contains "package job attestations permission" "$WF" "attestations: write"
assert_file_contains "attestation skipped on pull_request" "$WF" \
    "if: github.event_name != 'pull_request'"
assert_file_contains "security audit job present" "$WF" "Dependency vulnerability audit"
assert_file_contains "govulncheck pinned version" "$WF" "govulncheck@v1.1.4"
assert_file_contains "CI fails on remaining govulncheck vulnerabilities" "$WF" \
    "govulncheck reported reachable vulnerabilities after the downstream patch"
assert_file_not_contains "CI no longer downgrades govulncheck findings to warning" "$WF" \
    "::warning::govulncheck reported"
assert_file_contains "Alpine BusyBox ash tests present" "$WF" "ash tests/run-all.sh"
assert_file_contains "dash syntax check present" "$WF" "dash -n"

printf '\n--- downstream security patch pins and reproducibility controls ---\n'
PATCH_FILE="$REPO_DIR/patches/upstream-v2.0.44-security.patch"
PATCH_SHA_FILE="$PATCH_FILE.sha256"
APPLY_SCRIPT="$REPO_DIR/scripts/apply-upstream-patch.sh"
assert_file_exists "downstream patch present" "$PATCH_FILE"
assert_file_exists "downstream patch checksum file present" "$PATCH_SHA_FILE"
assert_file_exists "downstream patch applier present" "$APPLY_SCRIPT"
assert_file_exists "downstream patch documentation present" "$REPO_DIR/patches/UPSTREAM_PATCH.md"
_patch_sha=""
if command -v sha256sum >/dev/null 2>&1; then
    _patch_sha=$(sha256sum "$PATCH_FILE" | awk '{print $1}')
elif command -v shasum >/dev/null 2>&1; then
    _patch_sha=$(shasum -a 256 "$PATCH_FILE" | awk '{print $1}')
elif command -v openssl >/dev/null 2>&1; then
    _patch_sha=$(openssl dgst -sha256 "$PATCH_FILE" | awk '{print $NF}')
fi
assert_eq "downstream patch checksum is computable" 64 "${#_patch_sha}"
assert_file_contains "patch checksum file matches actual patch" "$PATCH_SHA_FILE" "$_patch_sha"
assert_file_contains "applier pins patch checksum" "$APPLY_SCRIPT" "$_patch_sha"
assert_file_contains "workflow pins patch checksum" "$WF" "DOWNSTREAM_PATCH_SHA256: $_patch_sha"
assert_file_contains "workflow pins downstream Go 1.26.12" "$WF" \
    'DOWNSTREAM_GO_VERSION: "1.26.12"'
assert_file_contains "workflow pins DTLS v3.1.14" "$WF" \
    "DOWNSTREAM_PION_DTLS_VERSION: v3.1.14"
assert_file_contains "workflow pins x/net v0.64.0" "$WF" \
    "DOWNSTREAM_XNET_VERSION: v0.64.0"
assert_file_contains "workflow applies verified downstream patch" "$WF" \
    "scripts/apply-upstream-patch.sh upstream project"
assert_file_contains "workflow checks built Go version" "$WF" "Expected Go toolchain"
assert_file_contains "workflow enforces reproducible binaries" "$WF" \
    "Non-reproducible binary build"
assert_file_contains "workflow verifies embedded DTLS version" "$WF" \
    "github.com/pion/dtls/v3"
assert_file_contains "workflow verifies embedded x/net version" "$WF" \
    "golang.org/x/net"
assert_file_contains "MANIFEST records downstream patch file" "$WF" \
    'DOWNSTREAM_PATCH_FILE=${DOWNSTREAM_PATCH_FILE}'
assert_file_contains "MANIFEST records downstream patch SHA" "$WF" \
    'DOWNSTREAM_PATCH_SHA256=${DOWNSTREAM_PATCH_SHA256}'
assert_file_contains "MANIFEST records Pion DTLS version" "$WF" \
    'PION_DTLS_V3=${PION_DTLS_VERSION}'
assert_file_contains "MANIFEST records x/net version" "$WF" \
    'GOLANG_X_NET=${XNET_VERSION}'
assert_file_contains "patch upgrades toolchain" "$PATCH_FILE" "+toolchain go1.26.12"
assert_file_contains "patch upgrades Pion DTLS" "$PATCH_FILE" \
    "github.com/pion/dtls/v3 v3.1.14"
assert_file_contains "patch upgrades x/net" "$PATCH_FILE" "golang.org/x/net v0.64.0"
assert_file_contains "patch documentation keeps pinned upstream SHA" \
    "$REPO_DIR/patches/UPSTREAM_PATCH.md" \
    "97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21"

printf '\n--- TLS verification is never disabled in installer/update paths ---\n'
_bad_tls=""
for _f in install.sh bin/psiphon uninstall.sh; do
    if awk '!/^[[:space:]]*#/ && /curl/ && /(^|[[:space:]])(-k|--insecure)([[:space:]]|$)/' \
        "$REPO_DIR/$_f" | grep -q .; then
        _bad_tls="$_bad_tls $_f"
    fi
done
assert_eq "no curl -k/--insecure in installer/CLI" "" "$_bad_tls"

printf '\n--- version, docs, security and issue templates ---\n'
assert_eq "VERSION is 0.4.3" "0.4.3" "$(tr -d '\r\n' < "$REPO_DIR/VERSION" 2>/dev/null || true)"
for _rel in \
    CHANGELOG.md \
    SECURITY.md \
    V0.1.3_REPORT.md \
    .github/ISSUE_TEMPLATE/bug_report.yml
do
    if [ -s "$REPO_DIR/$_rel" ]; then
        pass "documentation present: $_rel"
    else
        fail "documentation present: $_rel"
    fi
done
assert_file_contains "README documents status --json" "$REPO_DIR/README.md" "status --json"
assert_file_contains "README documents psiphon wait" "$REPO_DIR/README.md" "psiphon wait"
assert_file_contains "README documents psiphon rollback" "$REPO_DIR/README.md" "psiphon rollback"
assert_file_contains "README documents psiphon version" "$REPO_DIR/README.md" "psiphon version"
assert_file_contains "README documents update --check" "$REPO_DIR/README.md" "update --check"
assert_file_contains "README documents rotate datastore caveat" "$REPO_DIR/README.md" \
    "datastore"
assert_file_contains "report records P1.3 NO-GO" "$REPO_DIR/V0.1.3_REPORT.md" "NO-GO"
assert_file_contains "CHANGELOG records 0.1.3" "$REPO_DIR/CHANGELOG.md" "0.1.3"
assert_file_contains "CHANGELOG records 0.2.1" "$REPO_DIR/CHANGELOG.md" "## 0.2.1"
assert_file_contains "CHANGELOG records 0.2.2" "$REPO_DIR/CHANGELOG.md" "## 0.2.2"
assert_file_contains "CHANGELOG records 0.3.0" "$REPO_DIR/CHANGELOG.md" "## 0.3.0"
assert_file_contains "CHANGELOG records 0.4.0" "$REPO_DIR/CHANGELOG.md" "## 0.4.0"
assert_file_contains "CHANGELOG records 0.4.1" "$REPO_DIR/CHANGELOG.md" "## 0.4.1"
assert_file_contains "CHANGELOG records 0.4.2" "$REPO_DIR/CHANGELOG.md" "## 0.4.2"
assert_file_contains "CHANGELOG records 0.4.3" "$REPO_DIR/CHANGELOG.md" "## 0.4.3"
RELEASE_NOTES_V043="$REPO_DIR/.github/release-notes/v0.4.3.md"
assert_file_exists "v0.4.3 release notes present" "$RELEASE_NOTES_V043"
assert_file_contains "v0.4.3 release notes describe Go readiness helper" "$RELEASE_NOTES_V043" "ops=socks5-check-v1"
assert_file_contains "compatibility matrix documented" "$REPO_DIR/docs/compatibility.md" "Compatibility matrix"
assert_file_contains "upgrade/recovery documentation present" "$REPO_DIR/docs/upgrading-and-recovery.md" "bootstrap"
RELEASE_NOTES_V042="$REPO_DIR/.github/release-notes/v0.4.2.md"
assert_file_exists "v0.4.2 release notes present" "$RELEASE_NOTES_V042"
assert_file_contains "v0.4.2 release notes describe DPI protection" "$RELEASE_NOTES_V042" "DPI_PROTECTION"
RELEASE_NOTES_V041="$REPO_DIR/.github/release-notes/v0.4.1.md"
assert_file_exists "v0.4.1 release notes present" "$RELEASE_NOTES_V041"
assert_file_contains "v0.4.1 release notes title" "$RELEASE_NOTES_V041" \
    "# v0.4.1 — Stabilization & Security Hardening Release"
RELEASE_NOTES_V040="$REPO_DIR/.github/release-notes/v0.4.0.md"
assert_file_exists "v0.4.0 release notes present" "$RELEASE_NOTES_V040"
assert_file_contains "v0.4.0 release notes title" "$RELEASE_NOTES_V040" \
    "# v0.4.0 — Advanced Networking (Multi-instance, Tunnel Pool, Optional uTLS Probe & Experimental NDM Proxy)"
RELEASE_NOTES_V030="$REPO_DIR/.github/release-notes/v0.3.0.md"
assert_file_exists "v0.3.0 release notes present" "$RELEASE_NOTES_V030"
assert_file_contains "v0.3.0 release notes title" "$RELEASE_NOTES_V030" \
    "# v0.3.0 — Watchdog 2.0, Service-Aware Health Checks & Region Pool"
RELEASE_NOTES_V021="$REPO_DIR/.github/release-notes/v0.2.1.md"
assert_file_exists "v0.2.1 release notes present" "$RELEASE_NOTES_V021"
RELEASE_NOTES_V022="$REPO_DIR/.github/release-notes/v0.2.2.md"
assert_file_exists "v0.2.2 release notes present" "$RELEASE_NOTES_V022"
assert_file_contains "v0.2.2 release notes title" "$RELEASE_NOTES_V022" \
    "# v0.2.2 — Watchdog Reliability, Listener Preflight & Modern Xray Export"
assert_file_contains "v0.2.2 release notes describe xray-legacy" \
    "$RELEASE_NOTES_V022" "xray-legacy"
assert_file_contains "v0.2.1 release notes title" "$RELEASE_NOTES_V021" \
    "# v0.2.1 — BusyBox Compatibility Hotfix"
assert_file_contains "v0.2.1 release notes explain gzip tar fix" \
    "$RELEASE_NOTES_V021" "FEATURE_TAR_AUTODETECT"
assert_file_contains "v0.2.1 release notes describe CI compatibility" \
    "$RELEASE_NOTES_V021" "BusyBox ash"
assert_file_contains "v0.2.1 release notes thank reporter" \
    "$RELEASE_NOTES_V021" "Thank you to the user who reported"
assert_file_contains "SECURITY documents reporting process" "$REPO_DIR/SECURITY.md" \
    "Report"

printf '\n--- audit CI integrity & reproducibility invariants (A-67..A-70, A-77) ---\n'
assert_file_contains "A-67: package job requires non-empty binary and .sha256 for core and probe" \
    "$WF" 'for component in psiphon-tunnel-core psiphon-probe; do'
assert_file_contains "A-67: package job byte-compares sha256sum output against .sha256" \
    "$WF" 'cmp -s "$actual_sum" "${asset}.sha256"'
assert_file_not_contains "A-67: no optional if [ -f ... .sha256 ] skip" \
    "$WF" 'if [ -f "binaries/psiphon-tunnel-core-linux-${arch}.sha256" ]'
assert_file_contains "A-68: core reproducibility rebuild uses isolated GOCACHE and -a" \
    "$WF" 'GOCACHE="$repro_cache" go build -a -mod=vendor'
assert_file_contains "A-68: probe reproducibility rebuild uses isolated GOCACHE and -a" \
    "$WF" 'GOCACHE="$repro_cache" go build -a "$@" -o "$repro"'
assert_file_contains "A-69: govulncheck rc=0 without confirmation exits 1" \
    "$WF" "govulncheck exited 0 without 'No vulnerabilities found' confirmation"
assert_file_contains "A-69: probe govulncheck rc=0 without confirmation exits 1" \
    "$WF" "govulncheck (psiphon-probe) exited 0 without 'No vulnerabilities found' confirmation"
assert_file_contains "A-70: SHA256SUMS includes VERSION" \
    "$WF" "install.sh uninstall.sh VERSION > SHA256SUMS"
assert_file_contains "A-70: package job checks lib/proc.sh in core archives" \
    "$WF" "lib/proc.sh"
assert_file_contains "A-70: package job validates psiphon-probe archive entries" \
    "$WF" 'for prel in psiphon-probe LICENSE VERSION; do'
assert_file_contains "A-70: package job enforces exact 11-entry SHA256SUMS completeness" \
    "$WF" 'package SHA256SUMS must list'
assert_file_contains "A-70: release verification checks exact count == 1 for all 11 assets" \
    "$WF" 'SHA256SUMS must list ${f} exactly once'
assert_file_contains "A-70: release verification requires 11 lines in SHA256SUMS" \
    "$WF" 'expected 11'
assert_file_contains "A-77: upstream_tag workflow_dispatch description reflects pinned commit" \
    "$WF" 'empty = pinned default, matching pinned commit required'
assert_file_not_contains "A-77: upstream_tag description does not claim latest upstream release" \
    "$WF" 'empty = latest upstream release'

finish_tests
