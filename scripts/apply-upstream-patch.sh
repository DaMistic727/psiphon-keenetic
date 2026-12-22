#!/bin/sh
# Apply the verified downstream security patch to the pinned upstream
# psiphon-tunnel-core checkout. POSIX sh / BusyBox ash compatible.
#
# Usage: scripts/apply-upstream-patch.sh <upstream-dir> [project-dir]
set -eu

EXPECTED_UPSTREAM_TAG="v2.0.44"
EXPECTED_UPSTREAM_SHA="97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21"
PATCH_NAME="upstream-v2.0.44-security.patch"
EXPECTED_PATCH_SHA256="81ded7494d73e06d75b7898a6c266ecfc712f0a09d4e61a39e0e1ef25db7367c"
EXPECTED_GO_VERSION="1.26.12"
EXPECTED_DTLS_VERSION="v3.1.14"
EXPECTED_XNET_VERSION="v0.64.0"

usage() {
    echo "usage: $0 <upstream-psiphon-tunnel-core-dir> [project-dir]" >&2
    exit 2
}

[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
upstream=$1
project=${2:-}
if [ -z "$project" ]; then
    script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
    project=$(CDPATH='' cd -- "$script_dir/.." && pwd)
fi
case "$upstream" in
    /*) ;;
    *) upstream="$(pwd)/$upstream" ;;
esac
case "$project" in
    /*) ;;
    *) project="$(pwd)/$project" ;;
esac

fail() {
    printf 'apply-upstream-patch: %s\n' "$*" >&2
    exit 1
}

hash_file() {
    _hf_file=$1
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$_hf_file" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$_hf_file" | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$_hf_file" | awk '{print $NF}'
    else
        fail "no SHA-256 tool found (sha256sum, shasum or openssl)"
    fi
}

[ -d "$upstream" ] || fail "upstream directory not found: $upstream"
[ -d "$project" ] || fail "project directory not found: $project"
git -C "$upstream" rev-parse --git-dir >/dev/null 2>&1 || \
    fail "upstream checkout is not a git repository: $upstream"

patch_file="$project/patches/$PATCH_NAME"
sha_file="$patch_file.sha256"
[ -f "$patch_file" ] || fail "patch file not found: $patch_file"
[ -f "$sha_file" ] || fail "patch checksum file not found: $sha_file"

expected_from_file=$(awk 'NR == 1 { print $1 }' "$sha_file")
[ "$expected_from_file" = "$EXPECTED_PATCH_SHA256" ] || \
    fail "checksum file does not match pinned patch checksum"
actual_patch_hash=$(hash_file "$patch_file")
[ "$actual_patch_hash" = "$EXPECTED_PATCH_SHA256" ] || \
    fail "patch checksum mismatch: got $actual_patch_hash"

upstream_head=$(git -C "$upstream" rev-parse HEAD)
[ "$upstream_head" = "$EXPECTED_UPSTREAM_SHA" ] || \
    fail "upstream HEAD $upstream_head does not match pinned $EXPECTED_UPSTREAM_TAG ($EXPECTED_UPSTREAM_SHA)"

if [ -n "$(git -C "$upstream" status --porcelain)" ]; then
    fail "upstream checkout must be clean before applying the patch"
fi

git -C "$upstream" apply --whitespace=nowarn --check "$patch_file" || \
    fail "downstream patch does not apply cleanly to $EXPECTED_UPSTREAM_TAG"
git -C "$upstream" apply --whitespace=nowarn "$patch_file" || fail "failed to apply downstream patch"

changed_files=$(
    git -C "$upstream" diff --name-only
    git -C "$upstream" ls-files --others --exclude-standard
)
[ -n "$changed_files" ] || fail "downstream patch produced no changes"
bad_files=$(printf '%s\n' "$changed_files" | awk '
    $0 != "go.mod" && $0 != "go.sum" && $0 !~ /^vendor\// { print }
')
[ -z "$bad_files" ] || fail "downstream patch touched unexpected paths: $bad_files"

grep -Fxq "toolchain go$EXPECTED_GO_VERSION" "$upstream/go.mod" || \
    fail "go.mod toolchain is not go$EXPECTED_GO_VERSION"
grep -Eq "^[[:space:]]*github\.com/pion/dtls/v3 $EXPECTED_DTLS_VERSION([[:space:]]|\$)" \
    "$upstream/go.mod" || fail "go.mod pion/dtls/v3 is not $EXPECTED_DTLS_VERSION"
grep -Eq "^[[:space:]]*golang\.org/x/net $EXPECTED_XNET_VERSION([[:space:]]|\$)" \
    "$upstream/go.mod" || fail "go.mod golang.org/x/net is not $EXPECTED_XNET_VERSION"

for module_entry in \
    '# github.com/pion/dtls/v3 v3.1.14' \
    '# github.com/pion/transport/v5 v5.0.0' \
    '# github.com/stretchr/testify v1.12.1' \
    '# go.yaml.in/yaml/v3 v3.0.5' \
    '# golang.org/x/crypto v0.60.0' \
    '# golang.org/x/mod v0.42.0' \
    '# golang.org/x/net v0.64.0' \
    '# golang.org/x/sync v0.25.0' \
    '# golang.org/x/sys v0.50.0' \
    '# golang.org/x/term v0.48.0' \
    '# golang.org/x/text v0.44.0' \
    '# golang.org/x/tools v0.52.0'
do
    grep -Fxq "$module_entry" "$upstream/vendor/modules.txt" || \
        fail "vendor/modules.txt is missing: $module_entry"
done

for vendored_source in \
    vendor/github.com/pion/dtls/v3/conn.go \
    vendor/github.com/pion/transport/v5/netctx/conn.go \
    vendor/golang.org/x/net/idna/idna.go
do
    [ -s "$upstream/$vendored_source" ] || \
        fail "vendored source missing: $vendored_source"
done

for mit_license in \
    vendor/github.com/pion/dtls/v3/LICENSE \
    vendor/github.com/pion/transport/v5/LICENSE \
    vendor/github.com/stretchr/testify/LICENSE \
    vendor/go.yaml.in/yaml/v3/LICENSE
do
    [ -s "$upstream/$mit_license" ] || fail "license missing: $mit_license"
    grep -qi 'MIT' "$upstream/$mit_license" || \
        fail "expected MIT license text in $mit_license"
done

for bsd_license in \
    vendor/golang.org/x/net/LICENSE \
    vendor/golang.org/x/crypto/LICENSE \
    vendor/golang.org/x/sys/LICENSE \
    vendor/golang.org/x/term/LICENSE \
    vendor/golang.org/x/text/LICENSE \
    vendor/golang.org/x/sync/LICENSE \
    vendor/golang.org/x/mod/LICENSE \
    vendor/golang.org/x/tools/LICENSE
do
    [ -s "$upstream/$bsd_license" ] || fail "license missing: $bsd_license"
    grep -q 'Redistribution and use in source and binary forms' \
        "$upstream/$bsd_license" || \
        fail "expected BSD-style license text in $bsd_license"
done

printf 'Applied downstream patch %s\n' "$PATCH_NAME"
printf '  upstream: %s (%s)\n' "$EXPECTED_UPSTREAM_TAG" "$EXPECTED_UPSTREAM_SHA"
printf '  patch sha256: %s\n' "$EXPECTED_PATCH_SHA256"
printf '  toolchain: go%s, pion/dtls/v3 %s, golang.org/x/net %s\n' \
    "$EXPECTED_GO_VERSION" "$EXPECTED_DTLS_VERSION" "$EXPECTED_XNET_VERSION"
