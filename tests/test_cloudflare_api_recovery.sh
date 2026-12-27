#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="${repo_root}/sing-box.sh"
fixture_root="$(mktemp -d)"
trap 'rm -rf -- "$fixture_root"' EXIT
source <(sed -n '/^cloudflare_api() {/,/^}/p' "$script")
source <(sed -n '/^verify_https_subscription() {/,/^}/p' "$script")
source <(sed -n '/^verify_local_subscription_content() {/,/^}/p' "$script")
work_dir="$fixture_root"
CF_API_TOKEN='cfut_abcdefghijklmnopqrstuv0123456789'
export work_dir CF_API_TOKEN
api_url='https://api.cloudflare.com/client/v4/accounts/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/cfd_tunnel/11111111-2222-3333-4444-555555555555/configurations'
sleep() { printf '%s\n' "$1" >> "$fixture_root/sleeps"; }
jq() {
    local argument
    for argument in "$@"; do
        if [[ "$argument" == *"$CF_API_TOKEN"* ]]; then
            printf 'jq token leak\n' > "$fixture_root/argv-leak"
            return 99
        fi
    done
    command jq "$@"
}
curl() {
    local output='' headers='' argument count config
    for argument in "$@"; do
        [[ "$argument" != *"$CF_API_TOKEN"* ]] || { echo 'token leaked in argv' >&2; return 99; }
    done
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -o) output="$2"; shift ;;
            -D) headers="$2"; shift ;;
            --config) config="$2"; shift ;;
        esac
        shift
    done
    if [ "${config:-}" = - ]; then
        cat > "$fixture_root/request-config"
        grep -Fq "Authorization: Bearer $CF_API_TOKEN" "$fixture_root/request-config"
    fi
    count=$(cat "$fixture_root/count")
    count=$((count + 1))
    printf '%s\n' "$count" > "$fixture_root/count"
    [ -z "$headers" ] || : > "$headers"
    case "$CASE:$count" in
        transient:1) printf '{"success":false,"errors":[{"code":1000,"message":"try again"}]}' > "$output"; printf 503 ;;
        rejected:*) printf '{"success":false,"errors":[{"code":9109,"message":"Invalid token %s"}]}' "$CF_API_TOKEN" > "$output"; printf 403 ;;
        application:*) printf '{"success":false,"errors":[{"code":1000,"message":"invalid config"}]}' > "$output"; printf 200 ;;
        post_timeout:*) : > "$output"; printf 000; return 28 ;;
        put_timeout_rejected:1) : > "$output"; printf 000; return 28 ;;
        put_server_rejected:1) printf '{"success":false}' > "$output"; printf 503 ;;
        put_rate_rejected:1) printf '{"success":false}' > "$output"; printf 429 ;;
        put_connect_rejected:1) : > "$output"; printf 000; return 7 ;;
        put_*_rejected:*) printf '{"success":false,"errors":[{"code":9109,"message":"forbidden"}]}' > "$output"; printf 403 ;;
        rate:1) printf 'Retry-After: 60\r\n' > "$headers"; printf '{"success":false}' > "$output"; printf 429 ;;
        verify:1) printf 'not ready' > "$output"; printf 404 ;;
        verify:2) printf 'old subscription' > "$output"; printf 200 ;;
        verify:*) printf 'bm9kZQ==\r\n' > "$output"; printf 200 ;;
        denied_verify:*) : > "$output"; printf 403 ;;
        *) printf '{"success":true,"result":{}}' > "$output"; printf 200 ;;
    esac
}

reset_case() { CASE="$1"; printf '0\n' > "$fixture_root/count"; : > "$fixture_root/sleeps"; }
reset_case transient
cloudflare_api GET "$api_url" > "$fixture_root/result" 2> "$fixture_root/error"
jq -e '.success == true' "$fixture_root/result" >/dev/null
[[ "$(cat "$fixture_root/count")" = 2 && "$CF_API_OUTCOME" = success ]]

reset_case rejected
if cloudflare_api GET "$api_url" > "$fixture_root/result" 2> "$fixture_root/error"; then exit 1; fi
[[ "$(cat "$fixture_root/count")" = 1 && "$CF_API_OUTCOME" = rejected ]]
grep -Fq '9109' "$fixture_root/error"
grep -Fq 'HTTP 403' "$fixture_root/error"
! grep -Fq "$CF_API_TOKEN" "$fixture_root/error"

reset_case application
if cloudflare_api PUT "$api_url" > /dev/null 2> "$fixture_root/error"; then exit 1; fi
[[ "$(cat "$fixture_root/count")" = 1 && "$CF_API_OUTCOME" = rejected ]]
grep -Fq 'invalid config' "$fixture_root/error"

reset_case post_timeout
if cloudflare_api POST "$api_url" > /dev/null 2> "$fixture_root/error"; then exit 1; fi
[[ "$(cat "$fixture_root/count")" = 1 && "$CF_API_OUTCOME" = unknown ]]

for CASE in put_timeout_rejected put_server_rejected; do
    reset_case "$CASE"
    if cloudflare_api PUT "$api_url" > /dev/null 2> "$fixture_root/error"; then exit 1; fi
    [[ "$(cat "$fixture_root/count")" = 2 && "$CF_API_OUTCOME" = unknown ]]
done
for CASE in put_rate_rejected put_connect_rejected; do
    reset_case "$CASE"
    if cloudflare_api PUT "$api_url" > /dev/null 2> "$fixture_root/error"; then exit 1; fi
    [[ "$(cat "$fixture_root/count")" = 2 && "$CF_API_OUTCOME" = rejected ]]
done

reset_case rate
cloudflare_api POST "$api_url" > /dev/null 2> "$fixture_root/error"
[[ "$(cat "$fixture_root/count")" = 2 ]]
grep -Fqx '10' "$fixture_root/sleeps"

reset_case verify
printf 'bm9kZQ==\n' > "$fixture_root/sub.txt"
verify_https_subscription 'https://sub.example.com/secret' "$fixture_root/sub.txt"
[[ "$(cat "$fixture_root/count")" = 3 ]]

reset_case denied_verify
if verify_https_subscription 'https://sub.example.com/secret' "$fixture_root/sub.txt" 2> "$fixture_root/error"; then exit 1; fi
[[ "$(cat "$fixture_root/count")" = 1 ]]
grep -Fq 'HTTP 403' "$fixture_root/error"
get_nginx_subscription_port() { printf '8080\n'; }
get_nginx_subscription_paths() { printf '/test-path\n'; }
is_valid_http_subscription_path() { [[ "$1" = /test-path ]]; }
reset_case verify
printf '2\n' > "$fixture_root/count"
verify_local_subscription_content fixture.conf
reset_case denied_verify
if verify_local_subscription_content fixture.conf; then exit 1; fi
[[ ! -e "$fixture_root/argv-leak" ]]
printf 'Cloudflare API retry, redaction and HTTPS propagation tests passed.\n'
