#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="${repo_root}/sing-box.sh"
tmp_root="$(mktemp -d)"
trap 'rm -rf "$tmp_root"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
extract_function() { sed -n "/^${1}() {/,/^}/p" "$script"; }

for name in \
    command_exists transaction_root_path transaction_expected_dir_mode \
    transaction_expected_file_mode transaction_expected_gid \
    validate_transaction_path_components validate_transaction_directory \
    ensure_transaction_directory validate_transaction_regular_file \
    ensure_transaction_regular_file write_transaction_schema_file \
    ensure_stable_transaction_root stable_transaction_lock_path \
    stable_transaction_lock_rank stable_transaction_lock_is_held \
    stable_transaction_highest_rank stable_transaction_lock_hook \
    legacy_transaction_lock_hook reset_stable_transaction_lock_state \
    acquire_stable_transaction_lock release_stable_transaction_lock \
    with_stable_transaction_lock validate_safe_legacy_lock \
    acquire_safe_legacy_lock release_safe_legacy_lock \
    acquire_transaction_lock_with_legacy release_transaction_lock_with_legacy \
    with_transaction_lock_with_legacy with_subscription_lock \
    encode_subscription_source read_strict_subscription_generation_file \
    select_cfy_subscription_source_locked publish_subscriptions_locked \
    mutate_base_subscription_locked mutate_base_subscription \
    get_base_subscription_generation_locked get_base_subscription_generation \
    restore_argo_transition_subscription_locked restore_argo_transition_subscription \
    is_valid_subscription_domain is_argo_hostname validate_uuid_value sanitize_node_name \
    format_vless_endpoint update_vless_argo_domain_file update_argo_subscription_file \
    rebuild_argo_client_address_set_file has_legacy_only_argo_subscription \
    ensure_argo_subscription_template_file rebuild_argo_transition_subscription_file \
    publish_tracked_argo_transition_subscription_locked change_argo_transition_subscription \
    repair_missing_argo_subscription_locked repair_missing_argo_subscription; do
    source_text="$(extract_function "$name")"
    [[ -n "$source_text" ]] || fail "missing function: $name"
    source /dev/stdin <<< "$source_text"
done

red() { :; }; yellow() { :; }; green() { :; }; purple() { :; }
show_current_cfy_results() { return 0; }
work_dir="${tmp_root}/sing-box"
conf_dir="${work_dir}/conf"
client_dir="${work_dir}/url.txt"
combined_client_dir="${work_dir}/all-url.txt"
CFY_SOURCE_GENERATION_FILE="${work_dir}/cfy-source.generation"
SING_BOX_TRANSACTION_ROOT="${tmp_root}/transactions"
mkdir -p "$conf_dir"
: > "${work_dir}/.subscription.lock"
chmod 600 "${work_dir}/.subscription.lock"
installed_uuid='84c93180-8855-4fb5-82d7-e05ed475ee43'
# A stale shell identity must never leak into the recovered subscription.
uuid='7ae2f145-3e51-4261-8c81-cde449855d20'
NODE_NAME='Wrong Fresh Name'
cat > "${conf_dir}/inbounds.json" <<EOF
{"inbounds":[
 {"type":"vless","tag":"vless-ws-argo","listen":"127.0.0.1","listen_port":8001,
  "users":[{"uuid":"${installed_uuid}"}],"transport":{"type":"ws","path":"/vless-argo"}}
]}
EOF
cp "${conf_dir}/inbounds.json" "${tmp_root}/installed-inbounds.json"
custom_vmess="vmess://$(printf '%s' '{"v":"2","add":"other.example.com","id":"other-id","host":"other.example.com","sni":"other.example.com","allowInsecure":"1"}' | base64 | tr -d '\n\r')"
cat > "${tmp_root}/original.txt" <<EOF
vless://${uuid}@custom.example.com:443?security=reality&type=tcp#Unrelated-vless-reality-ipv4
vless://${installed_uuid}@203.0.113.10:12345?security=reality&sni=www.iij.ad.jp&type=tcp#JP-Existing_Name-vless-reality-ipv4
vless://${installed_uuid}@[2001:db8::10]:12345?security=reality&sni=www.iij.ad.jp&type=tcp#JP-Existing_Name-vless-reality-ipv6
vless://custom-id@private.example.com:8443?security=tls&sni=private.example.com&type=ws&host=private.example.com&path=%2Fvless-argo-custom#Custom
${custom_vmess}
trojan://custom-secret@custom.example.com:443#Custom-Trojan
EOF
# Exercise an unterminated last line, as edited custom subscription files allow.
printf 'ss://custom-extra' >> "${tmp_root}/original.txt"

reset_base() {
    cp "${tmp_root}/original.txt" "$client_dir"
    with_subscription_lock publish_subscriptions_locked || fail 'initial publication failed'
}

managed_links() {
    grep -E '^vless://[^[:space:]]*[?&]path=%2Fvless-argo([&#]|$)' "$client_dir"
}

assert_extras_preserved() {
    local expected="${tmp_root}/expected-extras.txt" actual="${tmp_root}/actual-extras.txt"
    cat "${tmp_root}/original.txt" > "$expected"
    printf '\n' >> "$expected"
    grep -Ev '^vless://[^[:space:]]*[?&]path=%2Fvless-argo([&#]|$)' "$client_dir" > "$actual"
    cmp -s "$expected" "$actual" || fail 'non-managed/custom nodes were changed'
    cmp -s "${tmp_root}/installed-inbounds.json" "${conf_dir}/inbounds.json" || fail 'installed credentials were mutated'
}

assert_published() {
    local decoded="${tmp_root}/decoded.txt"
    base64 -d "${work_dir}/base-sub.txt" > "$decoded"
    cmp -s "$client_dir" "$decoded" || fail 'base encoding does not match repaired URLs'
    base64 -d "${work_dir}/sub.txt" > "$decoded"
    cmp -s "$combined_client_dir" "$decoded" || fail 'served subscription does not match combined URLs'
    [[ "$(stat -c '%a' "$client_dir")" == 600 ]] || fail 'base subscription lost secret permissions'
}

reset_base
original_generation="$(get_base_subscription_generation)"
ArgoDomain=fixed.example.com
change_argo_transition_subscription fixed fixed.example.com user-edge.example.com 8443 1 || fail 'fixed transition failed to add missing Argo links'
[[ "$(managed_links | wc -l)" == 2 ]] || fail 'fixed recovery should add stable and preferred nodes'
grep -Fqx "vless://${installed_uuid}@fixed.example.com:8443?encryption=none&security=tls&sni=fixed.example.com&fp=chrome&type=ws&host=fixed.example.com&path=%2Fvless-argo#JP-Existing_Name-vless-ws-tls-argo" "$client_dir" || fail 'fixed stable link lost installed identity or prefix'
grep -Fq "vless://${installed_uuid}@user-edge.example.com:8443?" "$client_dir" || fail 'custom fallback address/port lost during recovery'
assert_extras_preserved
assert_published
[[ "$ARGO_TRANSITION_SUBSCRIPTION_OLD_GENERATION" == "$original_generation" ]] || fail 'tracked recovery lost old generation'
[[ -f "$ARGO_TRANSITION_SUBSCRIPTION_ROLLBACK_FILE" ]] || fail 'tracked recovery did not save rollback data'
restore_argo_transition_subscription "$ARGO_TRANSITION_SUBSCRIPTION_ROLLBACK_FILE" \
    "$ARGO_TRANSITION_SUBSCRIPTION_OLD_GENERATION" "$ARGO_TRANSITION_SUBSCRIPTION_NEW_GENERATION" || fail 'recovered links could not be rolled back'
cmp -s "${tmp_root}/original.txt" "$client_dir" || fail 'rollback did not preserve original bytes'
assert_published

# Quick activation and later repeated transitions remain one logical node set.
ArgoDomain=ready.trycloudflare.com
change_argo_transition_subscription quick '' '2001:db8::22' 2053 || fail 'quick transition failed to recover missing Argo link'
[[ "$(managed_links | wc -l)" == 1 ]] || fail 'quick recovery created duplicate nodes'
grep -Fqx "vless://${installed_uuid}@[2001:db8::22]:2053?encryption=none&security=tls&sni=ready.trycloudflare.com&fp=chrome&type=ws&host=ready.trycloudflare.com&path=%2Fvless-argo#JP-Existing_Name-vless-ws-tls-argo" "$client_dir" || fail 'quick recovery has incorrect endpoint or TLS fields'
assert_extras_preserved
ArgoDomain=second.example.com
change_argo_transition_subscription fixed second.example.com user-edge.example.com 443 || fail 'subsequent fixed transition failed'
[[ "$(managed_links | wc -l)" == 2 ]] || fail 'subsequent transition duplicated recovered nodes'
assert_extras_preserved
assert_published

# Start recovery is additive only: it must never retarget an existing node set.
snapshot_generation="$(get_base_subscription_generation)"
repair_missing_argo_subscription quick '' ignored.example.com 443 ignored.trycloudflare.com || fail 'existing-node start repair failed'
[[ "$(get_base_subscription_generation)" == "$snapshot_generation" ]] || fail 'start repair silently changed existing Argo nodes'
reset_base
repair_missing_argo_subscription fixed fixed.example.com fixed.example.com 443 fixed.example.com || fail 'explicit start failed to recover a missing fixed link'
[[ "$(managed_links | wc -l)" == 1 ]] || fail 'same stable/fallback endpoint should not duplicate nodes'
assert_extras_preserved
assert_published

# Invalid/ambiguous installed credentials must leave every public file intact.
reset_base
mkdir "${tmp_root}/before-failure"
for filename in url.txt base-sub.txt cfy-sub.txt all-url.txt all-sub.txt sub.txt; do
    cp "${work_dir}/${filename}" "${tmp_root}/before-failure/${filename}"
done
jq --arg other "$uuid" '.inbounds[0].users += [{uuid:$other}]' \
    "${tmp_root}/installed-inbounds.json" > "${conf_dir}/inbounds.json"
if repair_missing_argo_subscription quick '' edge.example.com 443 ready.trycloudflare.com; then
    fail 'ambiguous installed UUID was accepted'
fi
for filename in url.txt base-sub.txt cfy-sub.txt all-url.txt all-sub.txt sub.txt; do
    cmp -s "${work_dir}/${filename}" "${tmp_root}/before-failure/${filename}" || fail "failed recovery modified ${filename}"
done
cp "${tmp_root}/installed-inbounds.json" "${conf_dir}/inbounds.json"

# Inject a real publication rename failure after staging a recovered node.
mv() {
    local destination="${!#}"
    if [[ "$destination" == "${work_dir}/base-sub.txt" && "${FAIL_PUBLISH:-0}" == 1 ]]; then
        FAIL_PUBLISH=0
        return 1
    fi
    command mv "$@"
}
FAIL_PUBLISH=1
ArgoDomain=fixed.example.com
if change_argo_transition_subscription fixed fixed.example.com edge.example.com 443 1; then
    fail 'publication failure was hidden by recovery'
fi
unset -f mv
for filename in url.txt base-sub.txt cfy-sub.txt all-url.txt all-sub.txt sub.txt; do
    cmp -s "${work_dir}/${filename}" "${tmp_root}/before-failure/${filename}" || fail "publication rollback lost ${filename}"
done

# VMess-only legacy installs keep their template and never receive invented VLESS.
printf '%s\n' "$custom_vmess" > "$client_dir"
printf '%s\n' '{"inbounds":[{"type":"vmess","tag":"vmess-ws","users":[{"uuid":"old-id"}],"transport":{"type":"ws","path":"/vmess-argo"}}]}' > "${conf_dir}/inbounds.json"
with_subscription_lock publish_subscriptions_locked
legacy_generation="$(get_base_subscription_generation)"
repair_missing_argo_subscription fixed fixed.example.com edge.example.com 443 fixed.example.com || fail 'legacy start no-op failed'
[[ "$(get_base_subscription_generation)" == "$legacy_generation" ]] || fail 'start repair silently modified a legacy template'
change_argo_transition_subscription fixed fixed.example.com edge.example.com 443 || fail 'legacy transition compatibility failed'
[[ "$(grep -c '^vless://' "$client_dir" || true)" == 0 ]] || fail 'legacy VMess acquired a fictitious VLESS identity'
legacy_url="$(cat "$client_dir")"
printf '%s' "${legacy_url#vmess://}" | base64 -d | jq -e \
    '.host == "fixed.example.com" and .sni == "fixed.example.com" and .id == "other-id"' >/dev/null || fail 'legacy transition did not preserve credentials while updating domain'

printf 'Argo missing-subscription repair tests passed.\n'
