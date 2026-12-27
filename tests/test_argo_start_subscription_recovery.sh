#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="${repo_root}/sing-box.sh"
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
load_function() { source <(sed -n "/^${1}() {/,/^}/p" "$script"); }
for fn in _start_argo_with_subscription_locked start_argo_with_subscription \
    finish_transaction_release is_valid_subscription_domain \
    get_fixed_argo_subscription_domain create_argo_transition_snapshot \
    restore_argo_transition_snapshot extract_staged_argo_domain is_quick_argo_hostname; do
    load_function "$fn"
done
red() { :; }; yellow() { :; }; green() { :; }
work_dir="$tmp_dir/install"
conf_dir="$work_dir/conf"
client_dir="$work_dir/url.txt"
CFIP=edge.example.com CFPORT=443
mkdir -p "$conf_dir"
call_log="$tmp_dir/calls"
detect_usable_init_system() { printf '%s\n' "${BACKEND:-systemd}"; }
detect_argo_tunnel_mode() { printf '%s\n' "$MODE"; }
acquire_proxy_transaction_lock_checked() { printf 'lock\n' >> "$call_log"; return "${LOCK_STATUS:-0}"; }
release_proxy_transaction_lock() { printf 'unlock\n' >> "$call_log"; return "${RELEASE_STATUS:-0}"; }
partial_install_service_is_active() { [[ "$ACTIVE" = 1 ]]; }
wait_for_partial_install_argo_stably_active() { printf 'ready\n' >> "$call_log"; return "${READY_STATUS:-0}"; }
argo_quick_retry_allowed() { printf 'cooldown\n' >> "$call_log"; return "${COOLDOWN_STATUS:-0}"; }
_transition_to_quick_argo_locked() { printf 'transition\n' >> "$call_log"; return "${TRANSITION_STATUS:-0}"; }
start_argo() { printf 'start\n' >> "$call_log"; return "${START_STATUS:-0}"; }
report_argo_startup_failure() { printf 'diagnostic\n' >> "$call_log"; }
has_legacy_only_argo_subscription() { return 1; }
wait_for_new_quick_argo_domain() { printf '%s\n' "${QUICK_DOMAIN:-ready.trycloudflare.com}"; return "${DOMAIN_STATUS:-0}"; }
repair_missing_argo_subscription() { printf 'repair %s\n' "$*" >> "$call_log"; return "${REPAIR_STATUS:-0}"; }
mutate_base_subscription() { printf 'update %s\n' "$*" >> "$call_log"; return "${REPAIR_STATUS:-0}"; }

reset_case() {
    MODE=quick ACTIVE=0 READY_STATUS=0 COOLDOWN_STATUS=0 TRANSITION_STATUS=0
    LOCK_STATUS=0 RELEASE_STATUS=0 START_STATUS=0 DOMAIN_STATUS=0 REPAIR_STATUS=0
    : > "$call_log"
    printf 'vless://installed@203.0.113.1:443?security=reality&type=tcp#Existing\n' > "$client_dir"
    rm -f "$work_dir/argo-domain"
}

for BACKEND in systemd openrc; do
    reset_case
    start_argo_with_subscription || fail "$BACKEND inactive Quick start failed"
    [[ "$(cat "$call_log")" = $'lock\ncooldown\ntransition\nunlock' ]] || fail 'inactive Quick bypassed its single transactional refresh'

    reset_case
    COOLDOWN_STATUS=1
    if start_argo_with_subscription; then fail 'Quick cooldown was ignored'; fi
    [[ "$(cat "$call_log")" = $'lock\ncooldown\nunlock' ]] || fail 'cooldown mutated service or subscription'

    reset_case
    ACTIVE=1
    start_argo_with_subscription || fail 'active Quick could not recover missing subscription'
    [[ "$(cat "$call_log")" = $'lock\nready\nrepair quick  edge.example.com 443 ready.trycloudflare.com\nunlock' ]] || fail 'active Quick restarted or used incorrect hostname'

    reset_case
    MODE=remote
    printf 'fixed.example.com\n' > "$work_dir/argo-domain"
    start_argo_with_subscription || fail 'fixed start did not use persisted hostname'
    [[ "$(cat "$call_log")" = $'lock\nstart\nready\nrepair fixed fixed.example.com edge.example.com 443 fixed.example.com\nunlock' ]] || fail 'fixed start recovered incorrect node'

    reset_case
    MODE=remote READY_STATUS=1
    printf 'fixed.example.com\n' > "$work_dir/argo-domain"
    if start_argo_with_subscription; then fail 'unready service published subscription'; fi
    [[ "$(cat "$call_log")" = $'lock\nstart\nready\ndiagnostic\nunlock' ]] || fail 'service readiness failure did not preserve subscription'
done

reset_case
MODE=remote
if start_argo_with_subscription; then fail 'missing fixed hostname was silently invented'; fi
[[ "$(cat "$call_log")" = $'lock\nstart\nready\nunlock' ]] || fail 'missing hostname published subscription'

reset_case
MODE=remote
printf 'vless://installed@custom.example.com:8443?security=tls&type=ws&path=%%2Fvless-argo&sni=fixed.example.com#Existing\n' >> "$client_dir"
start_argo_with_subscription || fail 'existing managed subscription was not preserved'
[[ "$(cat "$call_log")" = $'lock\nstart\nready\nunlock' ]] || fail 'existing subscription was needlessly republished'

reset_case
ACTIVE=1
printf 'vless://installed@custom.example.com:8443?security=tls&type=ws&path=%%2Fvless-argo&sni=old.trycloudflare.com#Existing\n' >> "$client_dir"
start_argo_with_subscription || fail 'active Quick did not synchronize its changed hostname'
[[ "$(cat "$call_log")" = $'lock\nready\nupdate update_argo_subscription_file ready.trycloudflare.com\nunlock' ]] || fail 'active Quick did not refresh stale subscription without restarting'

reset_case
ACTIVE=1
printf 'vless://installed@custom.example.com:8443?security=tls&type=ws&path=%%2Fvless-argo&sni=ready.trycloudflare.com#Existing\n' >> "$client_dir"
start_argo_with_subscription || fail 'active Quick with current hostname failed'
[[ "$(cat "$call_log")" = $'lock\nready\nunlock' ]] || fail 'already current Quick subscription was republished'

reset_case
LOCK_STATUS=2
status=0
start_argo_with_subscription || status=$?
[[ "$status" = 2 && "$(cat "$call_log")" = lock ]] || fail 'pending transaction did not block startup mutation'

reset_case
RELEASE_STATUS=2
status=0
start_argo_with_subscription || status=$?
[[ "$status" = 2 ]] || fail 'failed lock release was hidden'

# Fixed hostname metadata is part of the same service rollback snapshot.
snapshot_root="$tmp_dir/root"
mkdir -p "$snapshot_root/etc/systemd/system"
printf 'old service\n' > "$snapshot_root/etc/systemd/system/argo.service"
printf 'old.example.com\n' > "$work_dir/argo-domain"
systemctl() { [[ "$*" = daemon-reload ]]; }
snapshot=$(create_argo_transition_snapshot systemd "$snapshot_root")
printf 'new.example.com\n' > "$work_dir/argo-domain"
restore_argo_transition_snapshot "$snapshot" systemd "$snapshot_root" || fail 'Argo snapshot could not restore fixed hostname'
[[ "$(cat "$work_dir/argo-domain")" = old.example.com ]] || fail 'rollback left new fixed hostname behind'
rm -rf "$snapshot"

# A newly assigned hostname alone does not prove cloudflared survived startup.
load_function get_quick_tunnel
prepare_quick_argo_domain_capture() { printf 'capture\n' >> "$call_log"; }
restart_argo() { printf 'restart\n' >> "$call_log"; }
ensure_argo_binary() { return 0; }
purple='' re=''
reset_case
READY_STATUS=1
if get_quick_tunnel; then fail 'Quick allocation followed by process exit was accepted'; fi
[[ "$(cat "$call_log")" = $'cooldown\ncapture\nrestart\nready\ndiagnostic' ]] || fail 'Quick readiness was not checked after allocation'
reset_case
get_quick_tunnel || fail 'ready Quick tunnel was rejected'
[[ "$get_argodomain" = ready.trycloudflare.com ]] || fail 'ready Quick hostname was lost'

printf 'PASS: explicit Argo startup, readiness, fixed metadata and subscription recovery\n'
