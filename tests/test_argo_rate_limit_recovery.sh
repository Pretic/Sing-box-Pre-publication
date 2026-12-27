#!/usr/bin/env bash
set -euo pipefail

script="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/sing-box.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for function_name in render_argo_systemd_service render_argo_openrc_service \
    read_argo_transport_protocol argo_quick_rate_limited argo_quick_retry_allowed \
    report_argo_startup_failure retire_argo_transport_test_override \
    validate_argo_service_overrides write_argo_systemd_service; do
    source <(sed -n "/^${function_name}() {/,/^}/p" "$script")
done
red() { printf '%s\n' "$*"; }
yellow() { printf '%s\n' "$*"; }
ARGO_PORT=8001
work_dir="$tmp/work"
mkdir -p "$work_dir"
ARGO_LOG_FILE="$work_dir/argo.log"

# Run the actual generated ExecStart after expanding systemd's escaped dollars.
# A provisioning 429 must end at 75; other failures must retain their exit code.
cat > "$work_dir/argo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$ARGO_TEST_MESSAGE"
exit 7
EOF
chmod +x "$work_dir/argo"
render_argo_systemd_service quick > "$tmp/argo.service"
grep -qx 'RestartSec=60s' "$tmp/argo.service"
grep -qx 'RestartPreventExitStatus=75' "$tmp/argo.service"
grep -qx 'StartLimitBurst=3' "$tmp/argo.service"
execution=$(sed -n 's/^ExecStart=//p' "$tmp/argo.service")
execution=${execution//\/etc\/sing-box/$work_dir}
execution=${execution//\$\$/\$}
export ARGO_TEST_MESSAGE='quick tunnel provisioning failed with status 429'
status=0
bash -c "$execution" || status=$?
[[ "$status" == 75 ]]
argo_quick_rate_limited
if argo_quick_retry_allowed 2>/dev/null; then exit 1; fi
touch -d '20 minutes ago' "$ARGO_LOG_FILE"
argo_quick_retry_allowed
printf 'Registered tunnel connection\n' >> "$ARGO_LOG_FILE"
if argo_quick_rate_limited; then exit 1; fi
export ARGO_TEST_MESSAGE='failed to dial edge: timeout'
status=0
bash -c "$execution" || status=$?
[[ "$status" == 7 ]]
if argo_quick_rate_limited; then exit 1; fi

# A saved protocol is read as data, while new installs default to auto.
ARGO_SYSTEMD_SERVICE_FILE="$tmp/argo.service"
ARGO_OPENRC_SERVICE_FILE="$tmp/missing-init"
for protocol in auto quic http2; do
    render_argo_systemd_service token current "$protocol" > "$ARGO_SYSTEMD_SERVICE_FILE"
    [[ "$(read_argo_transport_protocol)" == "$protocol" ]]
done
rm "$ARGO_SYSTEMD_SERVICE_FILE"
[[ "$(read_argo_transport_protocol)" == auto ]]
if render_argo_systemd_service quick current 'quic;false' >/dev/null; then exit 1; fi

# Only the known plain transport override is archived; unknown overrides survive.
override_dir="$tmp/etc/systemd/system/argo.service.d"
mkdir -p "$override_dir"
cat > "$override_dir/90-transport-test.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=/etc/sing-box/argo tunnel --no-autoupdate --edge-ip-version auto --protocol quic run
EOF
printf '[Service]\nLimitNOFILE=8192\n' > "$override_dir/custom.conf"
retire_argo_transport_test_override "$tmp" >/dev/null 2>&1
[[ ! -e "$override_dir/90-transport-test.conf" && -f "$override_dir/custom.conf" ]]
[[ $(find "$override_dir" -name '.90-transport-test.conf.disabled.*' -type f | wc -l) == 1 ]]
validate_argo_service_overrides "$tmp"
# A resource override does not prevent replacing the managed base definition.
writer_calls=0
write_guarded_managed_service_definition() { writer_calls=$((writer_calls + 1)); }
write_argo_systemd_service token "$tmp"
[[ "$writer_calls" == 1 ]]
printf '[Service]\nExecStart=\nExecStart=/bin/foreign\n' > "$override_dir/custom-command.conf"
if write_argo_systemd_service token "$tmp" >/dev/null 2>&1; then exit 1; fi
[[ "$writer_calls" == 1 && -f "$override_dir/custom-command.conf" ]]
rm "$override_dir/custom-command.conf"
# Runtime and global drop-ins can also override the effective ExecStart.
mkdir -p "$tmp/run/systemd/system/service.d"
printf '[Service]\nEnvironment=TUNNEL_TOKEN=custom\n' > "$tmp/run/systemd/system/service.d/custom.conf"
if validate_argo_service_overrides "$tmp" >/dev/null 2>&1; then exit 1; fi
rm "$tmp/run/systemd/system/service.d/custom.conf"
printf '[Service]\nExecStartPost=/bin/custom\n' > "$override_dir/90-transport-test.conf"
cp "$override_dir/90-transport-test.conf" "$tmp/original"
if retire_argo_transport_test_override "$tmp" >/dev/null 2>&1; then exit 1; fi
cmp "$tmp/original" "$override_dir/90-transport-test.conf"

# A failed fixed-tunnel protocol activation restores the previous service,
# while a concurrent-writer conflict retains evidence instead of overwriting.
source <(sed -n '/^_change_fixed_argo_transport_locked() {/,/^}/p' "$script")
snapshot_dir="$tmp/transport-snapshot"
mkdir "$snapshot_dir"
create_argo_transition_snapshot() { printf '%s\n' "$snapshot_dir"; }
activation_status=1
activate_argo_service_mode() { return "$activation_status"; }
wait_for_partial_install_argo_stably_active() { return 0; }
restores=0
restore_argo_transition_snapshot() { restores=$((restores + 1)); }
restart_argo() { return 0; }
status=0
_change_fixed_argo_transport_locked token systemd >/dev/null 2>&1 || status=$?
[[ "$status" == 1 && "$restores" == 1 && ! -e "$snapshot_dir" ]]
mkdir "$snapshot_dir"
activation_status=2
status=0
_change_fixed_argo_transport_locked token systemd >/dev/null 2>&1 || status=$?
[[ "$status" == 2 && "$restores" == 1 && -d "$snapshot_dir" ]]

printf 'Argo rate limit, protocol persistence and override recovery tests passed.\n'
