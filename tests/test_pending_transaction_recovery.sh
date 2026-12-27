#!/usr/bin/env bash
set -euo pipefail
umask 077

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="${repo_root}/sing-box.sh"
fixture_root="$(mktemp -d)"
trap 'rm -rf -- "$fixture_root"' EXIT
for function_name in \
    validate_transaction_path_components validate_port_value \
    is_valid_subscription_token is_valid_subscription_domain is_valid_subscription_path \
    is_valid_http_subscription_path reset_subscription_state load_subscription_state \
    render_nginx_subscription_location render_nginx_subscription_server \
    get_nginx_subscription_port get_nginx_subscription_paths \
    classify_nginx_subscription_config validate_managed_subscription_runtime \
    build_https_subscription_url backup_subscription_frontend_snapshot \
    restore_subscription_frontend_snapshot commit_subscription_frontend_state_transaction \
    recovery_private_path read_pending_transaction_recovery verify_recovered_subscription \
    archive_recovered_transaction recovery_snapshot_keeps_https_path \
    recover_subscription_snapshot recover_subscription_port_snapshot \
    _recover_pending_transaction_locked recover_pending_transaction; do
    source <(sed -n "/^${function_name}() {/,/^}/p" "$script")
done
red() { printf '%s\n' "$*" >> "$fixture_root/messages"; }
green() { printf '%s\n' "$*" >> "$fixture_root/messages"; }
nginx() { printf '%s\n' "$*" >> "$fixture_root/nginx-calls"; return 0; }
nginx_service_is_active() { return 0; }
verify_local_subscription_content() { return 0; }
command_exists() { command -v "$1" >/dev/null 2>&1; }
transaction_root_path() { printf '%s\n' "$fixture_root/transactions"; }
ensure_stable_transaction_root() {
    mkdir -p "$fixture_root/transactions/recoveries"
    chmod 700 "$fixture_root/transactions" "$fixture_root/transactions/recoveries"
}
acquire_transaction_lock_with_legacy() {
    printf 'acquire %s\n' "$1" >> "$fixture_root/locks"
    return "${LOCK_BUSY:-0}"
}
release_transaction_lock_with_legacy() { printf 'release %s\n' "$1" >> "$fixture_root/locks"; }
with_subscription_lock() {
    printf 'acquire subscription\n' >> "$fixture_root/locks"
    local rc=0
    "$@" || rc=$?
    printf 'release subscription\n' >> "$fixture_root/locks"
    return "$rc"
}
verify_https_subscription() {
    case "$1" in
        *bbbbbbbb*) return "${NEW_HTTPS_FAIL:-0}" ;;
        *) return "${OLD_HTTPS_FAIL:-0}" ;;
    esac
}
remove_owned_firewall_records_exact() { printf '%s\n' "$*" >> "$fixture_root/firewall-removals"; }
print_manual_https_route() { printf 'route %s %s %s\n' "$1" "$2" "$3" >> "$fixture_root/messages"; }
validate_installed_singbox_config_strict() { return 0; }
singbox_service_is_active() { return 0; }

old_token='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
new_token='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
write_state() {
    local target="$1" token="$2" https="$3"
    cat > "$target" <<EOF
SUB_TOKEN=$token
SUB_HTTP_PATH=/$token
SUB_HTTPS_ENABLED=$https
SUB_HTTPS_DOMAIN=sub.example.com
SUB_HTTPS_DOMAIN_MODE=separate
SUB_HTTPS_PATH=/$token
SUB_TUNNEL_MODE=remote
SUB_HTTPS_VERIFIED_AT=2026-12-12T00:00:00Z
EOF
    chmod 600 "$target"
}
prepare_case() {
    work_dir="$fixture_root/$1"
    conf_dir="$work_dir/conf"
    subscription_state_file="$work_dir/subscription.conf"
    NGINX_SUBSCRIPTION_CONF="$work_dir/nginx.conf"
    mkdir -p "$conf_dir"
    printf 'subscription\n' > "$work_dir/sub.txt"
    render_nginx_subscription_server 8080 "/$old_token" > "$NGINX_SUBSCRIPTION_CONF"
    write_state "$subscription_state_file" "$old_token" "${2:-0}"
    snapshot=$(backup_subscription_frontend_snapshot "$NGINX_SUBSCRIPTION_CONF" "$subscription_state_file" '' "$conf_dir")
    journal="$conf_dir/.durable-transaction.test"
    mkdir -m 700 "$journal"
    cat > "$journal/manifest" <<EOF
kind=subscription-https
stage=publishing
backup_path=$snapshot
service_was_active=1
old_port=8080
new_port=8080
EOF
    chmod 600 "$journal/manifest"
    printf '%s\n' "$journal" > "$conf_dir/.durable-transaction.pending"
    chmod 600 "$conf_dir/.durable-transaction.pending"
    render_nginx_subscription_server 8080 "/$new_token" > "$NGINX_SUBSCRIPTION_CONF"
    NEW_HTTPS_FAIL=0 OLD_HTTPS_FAIL=0 LOCK_BUSY=0
    : > "$fixture_root/locks"
}
assert_lock_order() {
    diff -u <(printf 'acquire mutation\nacquire subscription\nrelease subscription\nrelease mutation\n') "$fixture_root/locks"
}

# Final public config and an uncommitted but healthy pending state converge
# without reverting a running installation.
prepare_case complete_pending
write_state "$snapshot/.subscription-state-pending.test" "$new_token" 1
recover_pending_transaction >/dev/null
[[ ! -e "$conf_dir/.durable-transaction.pending" ]]
grep -Fqx "SUB_TOKEN=$new_token" "$subscription_state_file"
grep -Fq "/$new_token" "$NGINX_SUBSCRIPTION_CONF"
[[ ! -e "$journal/before-recovery" ]]
assert_lock_order

# Enabling a separate HTTPS hostname reuses an existing token by default.
# The original HTTP state must not short-circuit the healthy pending HTTPS.
prepare_case enable_same_token
render_nginx_subscription_server 8080 "/$old_token" > "$NGINX_SUBSCRIPTION_CONF"
write_state "$snapshot/.subscription-state-pending.test" "$old_token" 1
recover_pending_transaction >/dev/null
[[ ! -e "$conf_dir/.durable-transaction.pending" ]]
grep -Fqx 'SUB_HTTPS_ENABLED=1' "$subscription_state_file"
[[ ! -e "$snapshot/.subscription-state-pending.test" ]]
assert_lock_order

# Failed verification of that same path is still ambiguous: the remote
# route can begin serving again after a transient outage. Keep the journal.
prepare_case enable_same_token_unavailable
render_nginx_subscription_server 8080 "/$old_token" > "$NGINX_SUBSCRIPTION_CONF"
write_state "$snapshot/.subscription-state-pending.test" "$old_token" 1
OLD_HTTPS_FAIL=1
if recover_pending_transaction >/dev/null; then exit 1; else [[ "$?" = 2 ]]; fi
[[ -f "$conf_dir/.durable-transaction.pending" ]]
[[ -f "$snapshot/.subscription-state-pending.test" ]]
grep -Fqx 'SUB_HTTPS_ENABLED=0' "$subscription_state_file"
OLD_HTTPS_FAIL=0
recover_pending_transaction >/dev/null
[[ ! -e "$conf_dir/.durable-transaction.pending" ]]
grep -Fqx 'SUB_HTTPS_ENABLED=1' "$subscription_state_file"

# A disable journal enters publishing before remote removal. Neither a
# pending disabled state nor a state committed just before interruption is
# proof of route removal. Roll back to, and verify, the original HTTPS state.
for disable_phase in pending state_written; do
    prepare_case "disable_$disable_phase" 1
    sed -i 's/kind=subscription-https$/kind=subscription-https-disable/' "$journal/manifest"
    render_nginx_subscription_server 8080 "/$old_token" > "$NGINX_SUBSCRIPTION_CONF"
    if [ "$disable_phase" = pending ]; then
        write_state "$snapshot/.subscription-state-pending.test" "$old_token" 0
    else
        write_state "$subscription_state_file" "$old_token" 0
    fi
    OLD_HTTPS_FAIL=1
    if recover_pending_transaction >/dev/null; then exit 1; else [[ "$?" = 2 ]]; fi
    [[ -f "$conf_dir/.durable-transaction.pending" ]]
    grep -Fqx 'SUB_HTTPS_ENABLED=1' "$subscription_state_file"
    OLD_HTTPS_FAIL=0
    recover_pending_transaction >/dev/null
    [[ ! -e "$conf_dir/.durable-transaction.pending" ]]
    grep -Fqx 'SUB_HTTPS_ENABLED=1' "$subscription_state_file"
done

# Once the durable committed checkpoint exists, a verified disabled runtime
# is completed instead of restoring a deliberately removed HTTPS route.
prepare_case disable_committed 1
sed -i -e 's/kind=subscription-https$/kind=subscription-https-disable/' \
    -e 's/stage=publishing/stage=committed/' "$journal/manifest"
render_nginx_subscription_server 8080 "/$old_token" > "$NGINX_SUBSCRIPTION_CONF"
write_state "$subscription_state_file" "$old_token" 0
OLD_HTTPS_FAIL=1
recover_pending_transaction >/dev/null
[[ ! -e "$conf_dir/.durable-transaction.pending" ]]
grep -Fqx 'SUB_HTTPS_ENABLED=0' "$subscription_state_file"

# A stopped origin provides no public evidence that a remote route was
# removed; it must not be treated as a successfully disabled subscription.
prepare_case disable_stopped 1
sed -i -e 's/kind=subscription-https$/kind=subscription-https-disable/' \
    -e 's/service_was_active=1/service_was_active=0/' "$journal/manifest"
printf '0\n' > "$snapshot/nginx.active"
render_nginx_subscription_server 8080 "/$old_token" > "$NGINX_SUBSCRIPTION_CONF"
write_state "$snapshot/.subscription-state-pending.test" "$old_token" 0
if recover_pending_transaction >/dev/null; then exit 1; else [[ "$?" = 2 ]]; fi
[[ -f "$conf_dir/.durable-transaction.pending" ]]
[[ -f "$snapshot/.subscription-state-pending.test" ]]

# Failed new HTTPS route restores a previously working HTTP frontend.
prepare_case restore_http
write_state "$snapshot/.subscription-state-pending.test" "$new_token" 1
NEW_HTTPS_FAIL=1
printf 'owned_record=raw|4|8080|tcp\n' >> "$journal/manifest"
recover_pending_transaction >/dev/null
[[ ! -e "$conf_dir/.durable-transaction.pending" ]]
cmp "$NGINX_SUBSCRIPTION_CONF" "$snapshot/nginx.conf"
cmp "$subscription_state_file" "$snapshot/subscription.state"
grep -Fq 'raw|4|8080|tcp' "$fixture_root/firewall-removals"
[[ -s "$journal/before-recovery" ]]
assert_lock_order

# Missing prior remote HTTPS route remains blocked after local rollback;
# another --recover succeeds once that exact old route becomes healthy.
prepare_case restore_https 1
write_state "$snapshot/.subscription-state-pending.test" "$new_token" 1
NEW_HTTPS_FAIL=1 OLD_HTTPS_FAIL=1
if recover_pending_transaction >/dev/null; then exit 1; else [[ "$?" = 2 ]]; fi
[[ -f "$conf_dir/.durable-transaction.pending" ]]
grep -Fq "route sub.example.com ^/$old_token" "$fixture_root/messages"
OLD_HTTPS_FAIL=0
recover_pending_transaction >/dev/null
[[ ! -e "$conf_dir/.durable-transaction.pending" ]]

# Completed journals whose old backup has already been cleaned are safe to
# archive, provided the effective runtime is still valid.
prepare_case committed
sed -i 's/stage=publishing/stage=committed/' "$journal/manifest"
write_state "$subscription_state_file" "$new_token" 0
rm -rf -- "$snapshot"
recover_pending_transaction >/dev/null
[[ ! -e "$conf_dir/.durable-transaction.pending" ]]
grep -Fq "/$new_token" "$NGINX_SUBSCRIPTION_CONF"

# Neither a live transaction, an unknown firewall write nor a foreign
# snapshot may be unlocked or silently overwritten.
prepare_case busy
LOCK_BUSY=1
if recover_pending_transaction >/dev/null; then exit 1; else [[ "$?" = 1 ]]; fi
[[ -f "$conf_dir/.durable-transaction.pending" ]]
[[ "$(wc -l < "$fixture_root/locks")" = 1 ]]

prepare_case firewall_unknown
sed -i 's/stage=publishing/stage=firewall-mutating/' "$journal/manifest"
if recover_pending_transaction >/dev/null; then exit 1; else [[ "$?" = 2 ]]; fi
[[ -f "$conf_dir/.durable-transaction.pending" ]]

prepare_case foreign_snapshot
sed -i "s|backup_path=.*|backup_path=$fixture_root/foreign|" "$journal/manifest"
mkdir -m 700 "$fixture_root/foreign"
if recover_pending_transaction >/dev/null; then exit 1; else [[ "$?" = 2 ]]; fi
[[ -f "$conf_dir/.durable-transaction.pending" ]]
grep -Fq "/$new_token" "$NGINX_SUBSCRIPTION_CONF"

prepare_case insecure_snapshot
chmod 666 "$snapshot/nginx.conf"
if recover_pending_transaction >/dev/null; then exit 1; else [[ "$?" = 2 ]]; fi
[[ -f "$conf_dir/.durable-transaction.pending" ]]

prepare_case symlink_registry
mv "$conf_dir/.durable-transaction.pending" "$conf_dir/real-pending"
ln -s "$conf_dir/real-pending" "$conf_dir/.durable-transaction.pending"
if recover_pending_transaction >/dev/null; then exit 1; else [[ "$?" = 2 ]]; fi
[[ -L "$conf_dir/.durable-transaction.pending" ]]
printf 'Pending transaction recovery, state convergence, trust and lock tests passed.\n'
