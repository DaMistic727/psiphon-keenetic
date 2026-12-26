#!/bin/sh
# Thin compatibility wrapper around tests/run-all.sh (A-80).
_run_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
# shellcheck source=tests/run-all.sh
. "$_run_dir/run-all.sh"
