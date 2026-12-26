#!/bin/sh
# shellcheck disable=SC1091  # wrapper sourcing sibling run-all.sh
# Thin compatibility wrapper around tests/run-all.sh (A-80).
_run_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
. "$_run_dir/run-all.sh"
