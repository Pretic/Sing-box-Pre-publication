#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="${repo_root}/sing-box.sh"
tmp_dir=$(mktemp -d "${TMPDIR:-$repo_root}/.install-interaction.XXXXXX")
trap 'rm -rf -- "$tmp_dir"' EXIT
export TMPDIR="$tmp_dir"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# Extract production functions without running the manager's root/service
# entrypoint. Include the real publication and locking code: generating a
# subscription must still commit its served contents, not merely call a stub.
python3 - "$script" "$tmp_dir/functions.sh" "$tmp_dir/pause.sh" <<'PY'
import pathlib
import re
import sys

source = pathlib.Path(sys.argv[1]).read_text()
lines = source.splitlines(keepends=True)
names = '''
red green yellow purple reading command_exists
sanitize_node_name get_default_node_name format_node_name_prefix
prompt_node_name_enabled prompt_install_node_name read_installed_node_name
interactive_install auto_install prepare_existing_install
partial_install_state_path prepare_partial_install_resume
persist_partial_install_resume_state load_partial_install_resume_state
clear_partial_install_resume_state clear_install_complete_marker mark_install_complete
atomic_write_file atomic_write_secret_file
resolve_install_argo_selection use_quick_argo_fallback run_install_flow
transaction_root_path transaction_expected_dir_mode transaction_expected_file_mode
transaction_expected_gid validate_transaction_path_components
validate_transaction_directory ensure_transaction_directory
validate_transaction_regular_file ensure_transaction_regular_file
write_transaction_schema_file ensure_stable_transaction_root
stable_transaction_lock_path stable_transaction_lock_rank
stable_transaction_lock_is_held stable_transaction_highest_rank
stable_transaction_lock_hook legacy_transaction_lock_hook
acquire_stable_transaction_lock release_stable_transaction_lock
validate_safe_legacy_lock acquire_safe_legacy_lock release_safe_legacy_lock
acquire_transaction_lock_with_legacy release_transaction_lock_with_legacy
with_subscription_lock encode_subscription_source
read_strict_subscription_generation_file select_cfy_subscription_source_locked
publish_subscriptions_locked get_base_subscription_generation_locked
get_base_subscription_generation verify_base_subscription_generation_locked
publish_generated_base_locked publish_generated_base get_info
list_argo_client_addresses get_latest_argo_domain argo_quick_rate_limited
'''.split()

def extract(name):
    for start, line in enumerate(lines):
        if not re.match(r'^' + re.escape(name) + r'\(\) \{', line):
            continue
        if line.rstrip().endswith('}'):
            return line
        for end in range(start + 1, len(lines)):
            if lines[end].rstrip('\n') == '}':
                return ''.join(lines[start:end + 1])
    raise SystemExit('FAIL: missing production function ' + name)

defaults = [line for line in lines if line.startswith('export PROMPT_NODE_NAME=')]
if len(defaults) != 1:
    raise SystemExit('FAIL: missing node-name prompt default')
pathlib.Path(sys.argv[2]).write_text(''.join(defaults) + '\n'.join(map(extract, names)))
pauses = [line for line in lines if '[ "$need_pause" = true ] && read ' in line]
if len(pauses) != 1:
    raise SystemExit('FAIL: cannot locate the main-menu pause')
pathlib.Path(sys.argv[3]).write_text('need_pause=true\n' + pauses[0])
PY

cat > "$tmp_dir/fixture.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
fixture_root="$1"
case_root="$2"
scenario="$3"
source "$fixture_root/functions.sh"
work_dir="$case_root/runtime"
conf_dir="$work_dir/conf"
client_dir="$work_dir/url.txt"
combined_client_dir="$work_dir/all-url.txt"
CFY_SOURCE_GENERATION_FILE="$work_dir/cfy-source.generation"
SING_BOX_TRANSACTION_ROOT="$case_root/transactions"
mkdir -p "$conf_dir"
re='' purple=''
NODE_NAME='' SKIP_NODE_NAME_PROMPT=''
ARGO_MODE=auto ARGO_AUTH='' ARGO_DOMAIN='' ARGO_FIXED_READY=0
uuid=123e4567-e89b-42d3-a456-426614174000
password=AbCdEfGhJkMnPqRsTuVwXy12
private_key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
public_key=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
vless_port=24443 nginx_port=24444 hy2_port=24445 tuic_port=24446
CFIP=cdn.example.test CFPORT=443 INCLUDE_UDP_LINKS=0
hostname() { printf 'fixture-host\n'; }
get_country_code() { printf 'US\n'; }
check_singbox() { return 2; }
legacy_install_is_complete() { return 1; }

case "$scenario" in
    rename|default|eof|explicit|skip|disabled|resume|auto_install|non_tty|auto_helper)
        case "$scenario" in
            explicit) NODE_NAME=Existing-Label ;;
            skip) SKIP_NODE_NAME_PROMPT=1 ;;
            disabled) PROMPT_NODE_NAME=0 ;;
            resume) printf 'existing recovery record\n' > "$work_dir/install-resume.state" ;;
        esac
        run_install_flow() {
            printf '%s\n' "$NODE_NAME" > "$case_root/installed-name"
            printf '__INSTALL_ENTERED__\n'
        }
        if [ "$scenario" = auto_install ]; then
            auto_install
        elif [ "$scenario" = auto_helper ]; then
            INSTALL_INTERACTIVE=0
            prompt_install_node_name
            run_install_flow
        else
            interactive_install
        fi
        ;;
    pause)
        source "$fixture_root/pause.sh"
        reading '__NEXT_CHOICE__: ' next_choice
        printf '__NEXT_VALUE__=%s\n' "$next_choice"
        ;;
    generate|inherit|fresh_flow)
        # Only network and host/service installation effects are replaced.
        # get_info, credential preservation, generation checks and file
        # publication all execute their actual production implementations.
        get_public_ipv4() { printf '203.0.113.10\n'; }
        get_public_ipv6() { printf '[2001:db8::10]\n'; }
        get_realip() { return 1; }
        printf 'cloudflared: https://fresh.trycloudflare.com\n' > "$work_dir/argo.log"
        reading() {
            printf 'unexpected input\n' > "$case_root/unexpected-input"
            return 91
        }
        show_subscription_links() {
            printf 'unexpected display\n' > "$case_root/unexpected-display"
            return 92
        }
        INSTALL_INTERACTIVE=1 PROMPT_NODE_NAME=1
        if [ "$scenario" = inherit ]; then
            printf 'vless://11111111-1111-4111-8111-111111111111@203.0.113.7:443?type=tcp#Wrong_UUID-vless-reality-ipv4\n' \
                > "$client_dir"
            printf 'vless://%s@203.0.113.8:443?type=tcp#JP-Saved_Node-vless-reality-ipv4\n' \
                "$uuid" >> "$client_dir"
        fi
        if [ "$scenario" = fresh_flow ]; then
            detect_usable_init_system() { printf 'systemd\n'; }
            manage_packages() { return 0; }
            install_singbox() {
                printf '%s\n' "$ARGO_MODE" > "$case_root/selected-mode"
            }
            validate_singbox_config() { return 0; }
            main_systemd_services() { return 0; }
            enable_install_services() { return 0; }
            start_pending_install_services() { INSTALL_ARGO_READY=1; }
            add_nginx_conf() { return 0; }
            create_shortcut() { return 0; }
            prompt_install_argo_selection() {
                printf 'unexpected mode prompt\n' > "$case_root/unexpected-mode"
                return 93
            }
            run_install_flow > "$case_root/generation-output" 2>&1
        else
            get_info > "$case_root/generation-output" 2>&1
        fi
        [ ! -e "$case_root/unexpected-input" ] && [ ! -e "$case_root/unexpected-display" ]
        [ -s "$client_dir" ] && [ -s "$work_dir/sub.txt" ]
        cmp -s "$combined_client_dir" <(base64 -d "$work_dir/sub.txt")
        printf '__GENERATION_COMPLETE__\n'
        ;;
    *) printf 'unknown scenario\n' >&2; exit 99 ;;
esac
SH

# A real PTY is required: a pipe cannot detect accidental [-t 0] prompts or
# reproduce the leftover newline from a one-character menu pause.
python3 - "$tmp_dir" <<'PY'
import errno
import os
import pathlib
import pty
import re
import select
import subprocess
import sys
import time

root = pathlib.Path(sys.argv[1])
ansi = re.compile(r'\x1b\[[0-?]*[ -/]*[@-~]')

class Terminal:
    def __init__(self, name):
        self.directory = root / name
        self.directory.mkdir()
        self.master, slave = pty.openpty()
        environment = os.environ.copy()
        environment.pop('PROMPT_NODE_NAME', None)
        environment['TERM'] = 'xterm'
        self.process = subprocess.Popen(
            ['/bin/bash', '--noprofile', '--norc', str(root / 'fixture.sh'),
             str(root), str(self.directory), name],
            stdin=slave, stdout=slave, stderr=slave, env=environment,
        )
        os.close(slave)
        self.output = ''

    def read(self, seconds=0.15):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            ready, _, _ = select.select([self.master], [], [], max(0, deadline - time.monotonic()))
            if not ready:
                break
            try:
                data = os.read(self.master, 65536)
            except OSError as error:
                if error.errno != errno.EIO:
                    raise
                break
            if not data:
                break
            self.output += data.decode('utf-8', 'replace')
        return ansi.sub('', self.output)

    def until(self, text, seconds=8):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if text in self.read():
                return
            if self.process.poll() is not None:
                break
        raise AssertionError(f'{self.directory.name}: missing {text!r}: {self.output!r}')

    def send(self, data):
        os.write(self.master, data)

    def finish(self, expected=0):
        deadline = time.monotonic() + 10
        while self.process.poll() is None and time.monotonic() < deadline:
            self.read()
        self.read(0.05)
        status = self.process.poll()
        assert status is not None, f'{self.directory.name}: unexpected input wait: {self.output!r}'
        assert (status != 0 if expected == 'failure' else status == expected), \
            f'{self.directory.name}: exit={status}: {self.output!r}'
        return ansi.sub('', self.output)

    def close(self):
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait(timeout=2)
        os.close(self.master)

def naming(name, answer, expected_name=None):
    terminal = Terminal(name)
    try:
        terminal.until('请输入VPS名称')
        terminal.read(0.2)
        assert terminal.process.poll() is None, 'name prompt did not wait for input'
        assert not (terminal.directory / 'installed-name').exists(), 'installation ran before naming completed'
        terminal.send(answer)
        terminal.finish('failure' if name == 'eof' else 0)
        if name == 'eof':
            assert not (terminal.directory / 'installed-name').exists(), 'EOF entered installation'
        else:
            assert (terminal.directory / 'installed-name').read_text().strip() == expected_name
            assert terminal.output.count('请输入VPS名称') == 1, 'installation asked for the name twice'
    finally:
        terminal.close()

naming('rename', b'Blue VPS\n', 'US-Blue_VPS')
naming('default', b'\n', 'US-fixture-host')
naming('eof', b'\x04')
for name in ['explicit', 'skip', 'disabled', 'resume', 'auto_install', 'auto_helper']:
    terminal = Terminal(name)
    try:
        output = terminal.finish()
        assert '__INSTALL_ENTERED__' in output
        assert '请输入VPS名称' not in output, f'{name} unexpectedly prompted'
        if name == 'explicit':
            assert (terminal.directory / 'installed-name').read_text().strip() == 'Existing-Label'
    finally:
        terminal.close()

directory = root / 'non_tty'
directory.mkdir()
result = subprocess.run(['/bin/bash', str(root / 'fixture.sh'), str(root), str(directory), 'non_tty'],
                        input=b'', stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=8)
assert result.returncode == 0 and b'__INSTALL_ENTERED__' in result.stdout
assert '请输入VPS名称'.encode() not in result.stdout

terminal = Terminal('pause')
try:
    terminal.until('按回车')
    terminal.send(b'x\n')
    terminal.until('__NEXT_CHOICE__')
    terminal.read(0.2)
    assert '__NEXT_VALUE__' not in terminal.output, 'pause leaked its Enter into the next menu'
    assert terminal.process.poll() is None, 'next menu did not wait for a separate answer'
    terminal.send(b'1\n')
    assert '__NEXT_VALUE__=1' in terminal.finish()
finally:
    terminal.close()

for name, prefix in [('generate', 'US-fixture-host'), ('inherit', 'JP-Saved_Node'),
                     ('fresh_flow', 'US-fixture-host')]:
    terminal = Terminal(name)
    try:
        terminal.finish()
        output = (terminal.directory / 'generation-output').read_text()
        assert not re.search(r'(?:vless|vmess|hysteria2|tuic|https?)://', output), \
            f'{name}: generation displayed a node or subscription URL'
        assert 'ArgoDomain：' not in output, 'generation displayed the public tunnel hostname'
        urls = (terminal.directory / 'runtime' / 'url.txt').read_text()
        for suffix in ['vless-reality-ipv4', 'vless-reality-ipv6', 'vless-ws-tls-argo']:
            assert f'#{prefix}-{suffix}' in urls, f'{name}: missing preserved/default name for {suffix}'
        assert not (terminal.directory / 'unexpected-input').exists()
        assert not (terminal.directory / 'unexpected-display').exists()
        assert not (terminal.directory / 'unexpected-mode').exists()
        if name == 'fresh_flow':
            assert (terminal.directory / 'selected-mode').read_text().strip() == 'quick'
            assert (terminal.directory / 'runtime' / '.install-complete').exists()
    finally:
        terminal.close()
print('PASS: PTY naming, EOF, prompt gating, full-line pause, default Quick and silent generation')
PY

# Keep the chosen name through process reentry. Old records remain readable;
# their values are parsed as data and duplicate/unsafe names are rejected.
source "$tmp_dir/functions.sh"
work_dir="$tmp_dir/resume-state"
mkdir -p "$work_dir"
uuid=123e4567-e89b-42d3-a456-426614174000
password=AbCdEfGhJkMnPqRsTuVwXy12
private_key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
public_key=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
ARGO_MODE=quick ARGO_FIXED_READY=0 ARGO_DOMAIN=''
NODE_NAME=US-Blue_VPS
persist_partial_install_resume_state || fail 'chosen name was not saved'
state_file=$(partial_install_state_path)
cp "$state_file" "$tmp_dir/saved-state"
NODE_NAME=''
load_partial_install_resume_state || fail 'saved name could not be loaded'
[[ "$NODE_NAME" = US-Blue_VPS ]] || fail 'process reentry lost the chosen name'
NODE_NAME=Explicit-Override
load_partial_install_resume_state || fail 'explicit name prevented resume'
[[ "$NODE_NAME" = Explicit-Override ]] || fail 'resume overwrote an explicit name'

printf 'NODE_NAME=Duplicate\n' >> "$state_file"
NODE_NAME=''
if load_partial_install_resume_state; then fail 'duplicate saved names were accepted'; fi
sed '/^NODE_NAME=/d' "$tmp_dir/saved-state" > "$tmp_dir/legacy-state"
for unsafe_name in 'name with spaces' 'name/slash' '$(touch "$work_dir/executed")'; do
    cp "$tmp_dir/legacy-state" "$state_file"
    printf 'NODE_NAME=%s\n' "$unsafe_name" >> "$state_file"
    chmod 600 "$state_file"
    if load_partial_install_resume_state; then fail 'unsafe saved name was accepted'; fi
    [[ ! -e "$work_dir/executed" ]] || fail 'saved name was executed as shell code'
done
cp "$tmp_dir/legacy-state" "$state_file"
chmod 600 "$state_file"
NODE_NAME=''
load_partial_install_resume_state || fail 'old resume record without a name was rejected'
[[ -z "$NODE_NAME" ]] || fail 'old resume record invented a name'
printf 'PASS: saved node names, explicit override, legacy compatibility and strict data parsing\n'
