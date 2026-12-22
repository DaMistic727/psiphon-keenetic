#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (Phase 3): activation failure before service start (stable symlink
# creation fails after the new version dir was moved in) must take the same
# rollback path as a failed start: old pointer/links restored, new dir removed,
# old service running again, settings/datastore preserved.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

printf '\n--- setup working v0.1.0 with sentinels ---\n'
p3_root_new
p3_make_release 0.1.0 working
p3_set_latest 0.1.0
p3_clear_mock_logs
p3_run_install --version 0.1.0
assert_rc "baseline v0.1.0 install exits 0" 0 "$WD_RC"
assert_service_running "baseline v0.1.0"
printf '# activation-failure sentinel\n' >> "$P3_SETTINGS"
chmod 600 "$P3_SETTINGS"
cp "$P3_SETTINGS" "$ROOT/settings.expected"
printf 'datastore-sentinel\n' > "$P3_DATA_DIR/sentinel.txt"
cp "$P3_DATA_DIR/sentinel.txt" "$ROOT/sentinel.expected"

printf '\n--- symlink failure during update activation rolls back ---\n'
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
_real_ln="$P3_SYSTEM_ALLOWED/ln"
_fail_link="$P3_PREFIX/bin/psiphon.tmp."
cat > "$P3_MOCKBIN/ln" <<EOF
#!/bin/sh
# Fail exactly one stable-link creation (the active bin/psiphon symlink), then
# behave normally so rollback can relink the old version. Lock/gate ln calls
# are unaffected.
_count_file="\$PSIPHON_ROOT/ln.count"
_marker="\$PSIPHON_ROOT/ln.failed"
_n=0
if [ -r "\$_count_file" ]; then
    IFS= read -r _n < "\$_count_file" || _n=0
fi
case "\$_n" in ''|*[!0-9]*) _n=0 ;; esac
_n=\$((_n + 1))
printf '%s\n' "\$_n" > "\$_count_file"
case "\$*" in
    *"$_fail_link"*)
        if [ ! -e "\$_marker" ]; then
            : > "\$_marker"
            exit 1
        fi
        ;;
esac
exec "$_real_ln" "\$@"
EOF
chmod 755 "$P3_MOCKBIN/ln"

p3_clear_mock_logs
p3_run_install --update --version 0.2.0
assert_rc "activation failure exits nonzero" 1 "$WD_RC"
_comb=$(combined_output)
assert_contains "activation failure reports rollback" "$_comb" "rolled back to 0.1.0"
assert_contains "activation failure names symlink step" "$_comb" "cannot create stable symlinks"
assert_file_exists "mock ln failure was injected" "$ROOT/ln.failed"
assert_num_ge "rollback relinked old version after the injected failure" \
    "$(cat "$ROOT/ln.count" 2>/dev/null || echo 0)" 4

p3_assert_current_version "activation rollback" 0.1.0
p3_assert_installed_links "activation rollback" 0.1.0
p3_assert_active_layout "activation rollback" 0.1.0
assert_eq "only old version dir remains" "0.1.0 current " "$(p3_lib_entries)"
assert_path_gone "new 0.2.0 dir removed" "$P3_LIB_DIR/0.2.0"
assert_files_equal "settings bytes preserved" "$ROOT/settings.expected" "$P3_SETTINGS"
assert_files_equal "datastore sentinel preserved" "$ROOT/sentinel.expected" \
    "$P3_DATA_DIR/sentinel.txt"
assert_service_running "service running after activation rollback"
assert_ne "old service was restarted after rollback (supervisor)" \
    "$_old_sup" "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
assert_ne "old service was restarted after rollback (client)" \
    "$_old_cli" "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
p3_assert_no_temp_leftovers "activation rollback"

finish_tests
