#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="$repo_root/sing-box.sh"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
work_dir="$tmp"
client_dir="$tmp/url.txt"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
for name in is_valid_ipv4_address is_valid_ipv6_address mutate_client_ip_files get_direct_node_ip; do
    source <(sed -n "/^${name}() {/,/^}/p" "$script")
done

v4='vless://id@198.51.100.1:443?security=reality&sni=origin.example&pbk=pub#node-ipv4'
v6='vless://id@[2001:db8::1]:443?security=reality&sni=origin.example&pbk=pub#node-ipv6'
ws='vless://id@203.0.113.1:8443?security=tls&sni=tunnel.example&type=ws&host=tunnel.example&path=%2Fcustom#argo'
custom='anytls://secret@direct.example:443?sni=direct.example#custom'
printf '%s\n' "$v4" "$v6" "$ws" "$custom" > "$client_dir"
mutate_client_ip_files "$client_dir" ipv4 198.51.100.20
grep -Fqx "$v6" "$client_dir" || fail 'IPv4 update changed the existing IPv6 node'
grep -Fqx "$ws" "$client_dir" || fail 'IPv4 update changed custom-path Argo WS'
grep -Fqx "$custom" "$client_dir" || fail 'IPv4 update changed a custom hostname'
v4new='vless://id@198.51.100.20:443?security=reality&sni=origin.example&pbk=pub#node-ipv4'
grep -Fqx "$v4new" "$client_dir" || fail 'IPv4 update did not preserve credentials and query'
mutate_client_ip_files "$client_dir" ipv6 2001:db8::20
grep -Fqx "$v4new" "$client_dir" || fail 'IPv6 update changed the existing IPv4 node'
grep -Fqx 'vless://id@[2001:db8::20]:443?security=reality&sni=origin.example&pbk=pub#node-ipv6' "$client_dir"

# An absent family is restored from the current link without replacing it.
printf '%s\n' "$v6" > "$client_dir"
mutate_client_ip_files "$client_dir" ipv4 198.51.100.20
grep -Fqx "$v6" "$client_dir" || fail 'adding IPv4 dropped the old IPv6'
grep -Fqx "$v4new" "$client_dir" || fail 'missing IPv4 companion was not restored'

# Earlier releases rewrote both family hosts while leaving the old labels.
printf '%s\n' "$v4" "${v6/@\[2001:db8::1\]/@198.51.100.1}" "$ws" "$custom" > "$client_dir"
mutate_client_ip_files "$client_dir" dual 198.51.100.30 2001:db8::30
[[ $(grep -c 'security=reality' "$client_dir") == 2 ]] || fail 'dual restore kept collapsed duplicate nodes'
grep -Fqx 'vless://id@198.51.100.30:443?security=reality&sni=origin.example&pbk=pub#node-ipv4' "$client_dir"
grep -Fqx 'vless://id@[2001:db8::30]:443?security=reality&sni=origin.example&pbk=pub#node-ipv6' "$client_dir"
grep -Fqx "$ws" "$client_dir"
grep -Fqx "$custom" "$client_dir"
cp "$client_dir" "$tmp/once"
mutate_client_ip_files "$client_dir" dual 198.51.100.30 2001:db8::30
cmp -s "$client_dir" "$tmp/once" || fail 'dual restore is not idempotent'

# All direct protocols keep the exact independent password and transport query.
for proto in hysteria2 tuic anytls socks ss; do
    printf '%s\n' "$proto://opaque-secret@198.51.100.1:2345/?alpn=h3#node" > "$client_dir"
    mutate_client_ip_files "$client_dir" ipv6 2001:db8::40
    grep -Fqx "$proto://opaque-secret@198.51.100.1:2345/?alpn=h3#node" "$client_dir"
    grep -Fqx "$proto://opaque-secret@[2001:db8::40]:2345/?alpn=h3#node-ipv6" "$client_dir"
done

before=$(sha256sum "$client_dir")
if mutate_client_ip_files "$client_dir" dual 198.51.100.30 '2001:::bad'; then fail 'invalid IPv6 accepted'; fi
[[ $(sha256sum "$client_dir") == "$before" ]] || fail 'invalid family update changed subscriptions'
printf '%s\n' "$ws" "$custom" > "$client_dir"
before=$(sha256sum "$client_dir")
if mutate_client_ip_files "$client_dir" ipv4 198.51.100.30; then fail 'empty direct-node mutation reported success'; fi
[[ $(sha256sum "$client_dir") == "$before" ]]

red() { :; }
query_public_ip() { case "$1" in 4) printf '198.51.100.50\n';; 6) printf '2001:db8::50\n';; esac; }
TRACE='warp=off'
curl() {
    [[ " $* " == *' --noproxy * '* ]] || fail 'host WARP check inherited an HTTP proxy'
    printf '%s\n' "$TRACE"
}
[[ $(get_direct_node_ip 4) == 198.51.100.50 ]]
[[ $(get_direct_node_ip 6) == 2001:db8::50 ]]
TRACE=$'ip=104.28.0.1\nwarp=on\n'
if get_direct_node_ip 4; then fail 'system WARP egress published as a direct node'; fi
TRACE=$'warp=plus\r\n'
if get_direct_node_ip 6; then fail 'system WARP plus egress published as a direct node'; fi
printf 'Independent IPv4/IPv6 node updates and dual-stack restoration tests passed.\n'
