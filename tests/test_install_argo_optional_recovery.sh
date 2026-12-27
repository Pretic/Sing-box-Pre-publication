#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="${repo_root}/sing-box.sh"
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
load_function() { source <(sed -n "/^${1}() {/,/^}/p" "$script"); }
for fn in validate_port_value resolve_service_ports load_install_settings \
    is_valid_subscription_domain is_argo_hostname is_argo_tunnel_token validate_uuid_value \
    extract_argo_tunnel_id use_quick_argo_fallback resolve_install_argo_selection \
    atomic_write_secret_file partial_install_state_path persist_partial_install_resume_state \
    load_partial_install_resume_state start_pending_install_services \
    apply_partial_install_argo_selection repair_installation; do
    load_function "$fn"
done
red() { :; }
yellow() { :; }
green() { :; }
command_exists() { command -v "$1" >/dev/null 2>&1; }

# Reproduce a brand-new manager process: uppercase ports are read from disk,
# with no lowercase variables inherited from the first installation process.
cat > "$tmp_dir/install.env" <<'ENV'
PORT=24443
REALITY_PORT=24443
NGINX_PORT=24444
TUIC_PORT=24443
HY2_PORT=24444
ARGO_PORT=18001
ENV
env -u PORT -u REALITY_PORT -u NGINX_PORT -u TUIC_PORT -u HY2_PORT -u ARGO_PORT \
    -u vless_port -u nginx_port -u tuic_port -u hy2_port -u argo_port \
    INSTALL_ENV_FILE="$tmp_dir/install.env" bash -c '
        source <(sed "/^# 检查是否为root下运行/,$ d" "$1")
        [[ "$vless_port" = 24443 && "$nginx_port" = 24444 && "$tuic_port" = 24443 &&
           "$hy2_port" = 24444 && "$argo_port" = 18001 ]]
    ' _ "$script" || fail 'fresh-process resume did not initialize all saved ports'

ARGO_MODE=auto ARGO_DOMAIN=fixed.example.com ARGO_AUTH=''
if resolve_install_argo_selection; then fail 'partial fixed credentials silently fell back to Quick'; fi
[[ "$ARGO_MODE" = fixed ]] || fail 'invalid fixed selection changed to Quick'
ARGO_MODE=none
resolve_install_argo_selection || fail 'explicit no-Argo selection failed'
[[ "$ARGO_MODE" = none && "$ARGO_FIXED_READY" = 0 && -z "$ARGO_DOMAIN" ]] || fail 'no-Argo mode retained fixed state'
ARGO_MODE=fixed ARGO_DOMAIN=fixed.example.com
ARGO_AUTH=$(printf 'A%.0s' {1..100})
resolve_install_argo_selection || fail 'valid fixed selection failed'
[[ "$ARGO_FIXED_READY" = 1 ]] || fail 'fixed selection was not marked ready'

work_dir="$tmp_dir/install"
conf_dir="$work_dir/conf"
mkdir -p "$conf_dir"
uuid=123e4567-e89b-42d3-a456-426614174000
password=AbCdEfGhJkMnPqRsTuVwXy12
private_key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
public_key=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
ARGO_MODE=none ARGO_FIXED_READY=0 ARGO_DOMAIN=''
persist_partial_install_resume_state || fail 'no-Argo resume state was not saved'
cp "$work_dir/install-resume.state" "$tmp_dir/good-state"
ARGO_MODE=auto
load_partial_install_resume_state || fail 'no-Argo state did not load'
[[ "$ARGO_MODE" = none ]] || fail 'no-Argo selection was lost across restart'
printf 'ARGO_MODE=quick\n' >> "$work_dir/install-resume.state"
if load_partial_install_resume_state; then fail 'duplicate resume mode was accepted'; fi
cp "$tmp_dir/good-state" "$work_dir/install-resume.state"

printf '#!/bin/sh\nexit 0\n' > "$work_dir/argo"
chmod 700 "$work_dir/argo"
service_log="$tmp_dir/services.log"
partial_install_service_is_active() { [[ "$2" = sing-box ]]; }
validate_partial_install_resume_runtime() { return 0; }
wait_for_partial_install_singbox_ready() { return 0; }
wait_for_partial_install_argo_stably_active() { return "${ARGO_READY_STATUS:-1}"; }
report_argo_startup_failure() { printf 'diagnostic\n' >> "$service_log"; }
argo_quick_retry_allowed() { return "${COOLDOWN_STATUS:-0}"; }
prepare_quick_argo_domain_capture() { printf 'capture\n' >> "$service_log"; }
systemctl() {
    printf 'systemd %s\n' "$*" >> "$service_log"
    [[ "$*" != 'start argo' ]] || return "${ARGO_START_STATUS:-1}"
}
rc-service() {
    printf 'openrc %s\n' "$*" >> "$service_log"
    [[ "$*" != 'argo start' ]] || return "${ARGO_START_STATUS:-1}"
}
for backend in systemd openrc; do
    : > "$service_log"
    ARGO_MODE=none
    start_pending_install_services "$backend" || fail "$backend no-Argo install failed"
    [[ ! -s "$service_log" && "$INSTALL_ARGO_READY" = 0 ]] || fail "$backend started disabled Argo"

    ARGO_MODE=quick ARGO_FIXED_READY=0 ARGO_START_STATUS=1 COOLDOWN_STATUS=0
    start_pending_install_services "$backend" || fail "$backend optional Argo failure blocked base installation"
    [[ "$INSTALL_ARGO_READY" = 0 ]] || fail 'failed Argo was accepted'
    grep -q diagnostic "$service_log" || fail 'Argo failure had no diagnostic'

    : > "$service_log"
    COOLDOWN_STATUS=1
    start_pending_install_services "$backend" || fail '429 cooldown blocked core install'
    [[ ! -s "$service_log" ]] || fail 'cooldown triggered new request or erased rate-limit log'

    : > "$service_log"
    COOLDOWN_STATUS=0 ARGO_START_STATUS=0 ARGO_READY_STATUS=0
    start_pending_install_services "$backend" || fail 'expired cooldown prevented recovery'
    [[ "$INSTALL_ARGO_READY" = 1 ]] || fail 'recovered Argo was not marked ready'
    [[ "$(grep -c capture "$service_log")" = 1 ]] || fail 'fresh start did not reset domain log exactly once'
done

# Failed snapshot creation must never replace the still-good resume record.
acquire_proxy_transaction_lock_checked() { return 0; }
release_proxy_transaction_lock() { return 0; }
create_argo_transition_snapshot() { mktemp -d "$work_dir/.argo-transition.XXXXXX"; }
restore_argo_transition_snapshot() { printf 'restore\n' >> "$tmp_dir/rollback.log"; }
configure_install_argo_service() { printf 'configure\n' >> "$tmp_dir/configure.log"; }
cp() { return 1; }
status=0
apply_partial_install_argo_selection systemd || status=$?
unset -f cp
[[ "$status" = 1 ]] || fail 'snapshot copy error was not propagated'
cmp -s "$tmp_dir/good-state" "$work_dir/install-resume.state" || fail 'copy failure damaged live resume state'
[[ ! -e "$tmp_dir/rollback.log" && ! -e "$tmp_dir/configure.log" ]] || fail 'failed backup triggered live mutation'

# Repair of a complete install updates a managed template without starting a
# deliberately disabled tunnel or rotating the published Quick hostname.
printf '#!/bin/sh\nexit 0\n' > "$work_dir/sing-box"
chmod 700 "$work_dir/sing-box"
printf '{}\n' > "$conf_dir/inbounds.json"
is_install_complete() { return 0; }
validate_installed_singbox_config_strict() { return 0; }
detect_usable_init_system() { printf 'systemd\n'; }
migrate_argo_service_definition() { printf 'migrate\n' >> "$service_log"; }
finish_transaction_release() { local status="$1"; "$2" || return 2; return "$status"; }
PORT=24443 REALITY_PORT=24443 NGINX_PORT=24444 TUIC_PORT=24443 HY2_PORT=24444 ARGO_PORT=18001
: > "$service_log"
repair_installation || fail 'complete installation repair failed'
[[ "$(cat "$service_log")" = migrate ]] || fail 'repair started or restarted a service'

# An explicit replacement hostname on resume must not be silently ignored.
# Reusing the same fixed hostname still uses the saved credentials.
load_function run_install_flow
clear_install_complete_marker() { return 0; }
manage_packages() { return 0; }
prepare_partial_install_resume() {
    ARGO_MODE=fixed ARGO_DOMAIN=saved.example.com ARGO_AUTH=''
    return 0
}
migrate_argo_service_definition() { printf 'resume-validated\n' >> "$service_log"; return 1; }
: > "$service_log"
ARGO_MODE=auto ARGO_DOMAIN=replacement.example.com ARGO_AUTH='' INSTALL_INTERACTIVE=0
status=0
run_install_flow || status=$?
[[ "$status" = 1 && ! -s "$service_log" ]] || fail 'replacement hostname without credentials was ignored'
ARGO_MODE=auto ARGO_DOMAIN=saved.example.com ARGO_AUTH=''
status=0
run_install_flow || status=$?
[[ "$status" = 2 && "$(cat "$service_log")" = resume-validated ]] || fail 'same-host resume unnecessarily demanded credentials'
printf 'PASS: fresh-process ports, optional Argo, cooldown recovery and safe resume snapshots\n'
