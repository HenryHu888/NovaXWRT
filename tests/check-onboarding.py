#!/usr/bin/env python3
"""Native UCI and private files. No system configuration, services or network.

Use unshare -Ur python3 tests/check-onboarding.py for the private ubusd's ACL.
Build the host ubusd with its compiled socket directory under a writable temp dir.
"""
import fcntl
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

root = Path(__file__).resolve().parents[1] / 'packages/luci-app-onboarding/root/usr'
rpc = (root / 'share/rpcd/ucode/luci.onboarding').read_text().split("return { 'luci.onboarding': methods };")[0]
worker = (root / 'share/onboarding/import.uc').read_text()
shell = (root / 'sbin/novax-setup').read_text()
ucode = ['ucode']
if os.getenv('UCODE_LIB'):
    ucode.extend(['-L', os.environ['UCODE_LIB'] + '/*.so'])


def isolated(script):
    return (script.replace('/etc/config/', str(temp) + '/')
            .replace('/tmp/etc/passwall/var', str(temp / 'runtime'))
            .replace('/var/run/', str(temp) + '/').replace('/tmp/.uci/', str(temp) + '/delta/')
            .replace('cursor()', f"cursor('{temp}', '{temp}/delta', '')"))


def run(script, *args):
    path = temp / 'test.uc'
    path.write_text(isolated(script))
    subprocess.run([*ucode, str(path), *args], check=True, cwd=temp, timeout=10)


def requests():
    (temp / 'onboarding').write_text("config onboarding 'config'\n option completed '1'\n")
    (temp / 'passwall').write_text("config global\n option enabled '0'\n")
    script = rpc.replace("system('/usr/sbin/novax-setup '", "fake_launch('/usr/sbin/novax-setup '")
    assert "system(" not in script
    script = "let starts = 0;\nfunction fake_launch(s) { starts++; return 0; }\n" + script
    # In ucode a JS-style whitespace escape inside a bracket expression
    # can reject literal s and let a bare space through.
    for size in (128, 512, 2048, 2049):
        url = 'https://sub.fixture.invalid:443/api/v1/client/subscribe?token=s%20s&sig='.ljust(size, 's')
        for short in ([False, True] if size == 2048 else [False]):
            for remark in (['测' * 16, '测' * 17] if size == 512 else ['测试组']):
                (temp / 'novax-state').write_text('ready 0\n')
                args = {'remark': remark, 'url': url}
                fault = script.replace('f.write(body)', 'f.write(substr(body, 0, 384))') if short else script
                run(fault + """
let result = methods.subscribe_passwall.call({args:json(readfile('input'))});
print(result.ok ? 'launched\\n' : result.error + '\\n');
assert(starts == (result.ok ? 1 : 0));
""".replace("json(readfile('input'))", json.dumps(args, ensure_ascii=False)))
                if short or size > 2048 or len(remark.encode()) > 48:
                    assert not job.exists(), 'invalid or partial request left behind'
                else:
                    path = job / 'request'
                    assert job.stat().st_mode & 0o777 == 0o700
                    assert path.stat().st_mode & 0o777 == 0o600
                    assert json.loads(path.read_text()) == args
                    path.unlink()
                    job.rmdir()
    for url in ['https://fixture.invalid/' + tail for tail in ('a b', '?q=a b', 'a\tb', 'a\nb', 'a"b', 'a\\b')] + [
            'http://fixture.invalid/a', 'https://fixture.invalid:123456/a']:
        (temp / 'novax-state').write_text('ready 0\n')
        run(script + """
let result = methods.subscribe_passwall.call({args:{url:ARGV[0]}});
assert(result.error == 'url' && !starts, 'invalid URL reached the launcher');
""", url)
        assert not job.exists()
    print('PASS lowercase s, encoded URLs, whitespace, 128/512/2048 bytes, 48-byte remark, overflow, short write and private modes')


def service_lock():
    # Keep the actual service flock and EXIT trap. Fake only the input,
    # network commands and subscription child. A busy child exits with 75.
    part = isolated(shell).replace('/var/lock/', str(temp) + '/').replace('/usr/share/passwall/subscribe.lua', str(temp / 'subscribe.lua'))
    (temp / 'subscribe.lua').write_text('/usr/share/onboarding/import.uc\n')
    part = part.replace('case "$1" in', r"""
probe() { phase=ready; }
uci() { case "$2" in get) echo 0;; changes) :;; *) exit 44;; esac; }
jsonfilter() { echo https://example.invalid/fixture; }
curl() { echo synthetic > subscription; }
lua() { echo called > ../called; echo "config acl_rule 'new_manual'" >> ../passwall; return "$CHILD"; }
case "$1" in""")
    for locked, child, phase in [(True, 1, 'busy'), (False, 75, 'busy'), (False, 1, 'import_failed')]:
        job.mkdir(mode=0o700)
        (temp / 'called').unlink(missing_ok=True)
        initial = (temp / 'passwall').read_text()
        with (temp / 'passwall.lock').open('w') as lock:
            if locked:
                fcntl.flock(lock, fcntl.LOCK_EX)
            result = subprocess.run(['sh', '-c', part, 'test', 'import'], cwd=temp, timeout=5, check=False,
                                    env=dict(os.environ, CHILD=str(child)))
            assert result.returncode == int(locked)
        assert (temp / 'novax-state').read_text().split()[0] == phase and not job.exists()
        assert (temp / 'called').exists() != locked
        assert (temp / 'passwall').read_text() == initial + ('' if locked else "config acl_rule 'new_manual'\n")
    print('PASS service flock, busy subscription, no write, concurrent ACL preserved')


def transaction():
    # The input is what the private Lua cursor would serialize. Use the actual
    # compare, write, rename, restart decisions, verification and recovery.
    stage = worker.replace('system(', 'fake_command(').replace('popen(', 'fake_chain(').replace('sleep(1000)', 'continue')
    stage = stage.replace('// Called by subscribe.lua', r"""
import { writefile } from 'fs';
let scenario = ARGV[1], starts = 0, queries = 0, receipts = 0;
function fake_chain(cmd) {
    return {read: () => readfile('chain'), close: () => 0};
}
function fake_command(cmd) {
    let path = 'runtime';
    if (index(cmd, 'app.sh stop') >= 0) {
        unlink(path);
        if (scenario == 'stop_error') return 1;
    } else if (index(cmd, 'app.sh start') >= 0) {
        if (starts == 0) assert(receipts > 0, 'install DNS policy before starting proxy');
        if (++starts > 1) {
            if (scenario == 'acl_error') return 1;
            writefile(path, readfile('acl'));
            return 0;
        }
        writefile(path, readfile('global'));
        if (scenario == 'edit') writefile('passwall', readfile('passwall') + "config acl_rule 'new_manual'\n");
        if (scenario == 'pending') writefile('delta/passwall', "passwall.new_manual=acl_rule\n");
        if (scenario == 'start_error') return 1;
    } else if (index(cmd, 'v6dns-policy-apply') >= 0) {
        if (scenario == 'preflight' && starts == 0 && !receipts++) return 1;
        if (scenario == 'dns_error' && access(path)) return 1;
        if (scenario == 'stale' && access(path)) return 0;
        // The real applier includes a fresh pid in each successful receipt.
        writefile('v6dns-policy.state', (access(path) && starts == 1 ? 'ok (passwall_socks=1)' : 'ok (passwall_socks=0)') + ' ' + (++receipts));
    } else if (index(cmd, 'dig +short') >= 0 && access(path)) {
        if (scenario == 'late_socket' && queries++ == 0) return 9;
        if (scenario == 'closed') return 9;
        if (scenario == 'servfail' && queries++ == 0) return 1;
        if (scenario == 'second' && index(cmd, 'cp.cloudflare.com') >= 0) return 1;
    } else if (index(cmd, 'curl') >= 0) {
        if (scenario == 'late') writefile('passwall', readfile('passwall') + "config acl_rule 'new_manual'\n");
        if (scenario in ['acl_error','acl_only','failed']) return 1;
    }
    return 0;
}
// Called by subscribe.lua""")
    job.mkdir(mode=0o700)
    (job / 'delta').mkdir()
    before = "config global\n option enabled '0'\n option node 'novax_auto'\n option node_socks_port '1070'\n"
    url = 'https://example.invalid/'.ljust(2048, 'a')
    after = before.replace("enabled '0'", "enabled '1'") + (
        f"config subscribe_list 'sub_novax'\n option remark '测试组'\n option url '{url}'\n option md5 'fake'\n")
    (job / 'request').write_text(json.dumps({'remark': '测试组', 'url': url}))
    (job / 'previous').write_text(before)
    (job / 'novax_import').write_text(after)
    (temp / 'acl').write_text("ENABLED_ACLS='1'\nENABLED_DEFAULT_ACL='0'\nUSE_TABLES='nftables'\n")
    (temp / 'global').write_text("ACL_GLOBAL_node='novax_auto'\nACL_GLOBAL_redir_port='1041'\n")
    chain = ''.join(f'ip protocol {proto} counter meta mark 0x01 tproxy ip to :1041 comment "默认"\n' for proto in ('tcp', 'udp'))
    edited = "config acl_rule 'new_manual'\n"
    for scenario, phase in [
            ('ok', 'enabled'), ('busy', 'concurrent'), ('dirty', 'concurrent'), ('cli', 'concurrent'),
            ('edit', 'concurrent'), ('pending', 'concurrent'), ('late', 'concurrent'),
            ('preflight', 'start_failed'), ('failed', 'start_failed'), ('dns_error', 'start_failed'), ('no_global', 'start_failed'),
            ('late_socket', 'enabled'), ('closed', 'start_failed'), ('stale', 'start_failed'),
            ('servfail', 'start_failed'), ('second', 'start_failed'),
            ('start_error', 'start_failed'), ('stop_error', 'restore_failed'),
            ('acl_only', 'acl_restored'), ('acl_error', 'restore_failed')]:
        (job / 'result').unlink(missing_ok=True)
        (temp / 'passwall').write_text(before + (edited if scenario == 'busy' else ''))
        (temp / 'runtime').write_text((temp / 'acl').read_text() if scenario.startswith('acl_') else '')
        (temp / 'chain').write_text(chain.replace('默认', 'device') if scenario == 'no_global' else chain)
        (temp / 'v6dns-policy.state').write_text('ok (passwall_socks=1)')
        cli = temp / 'delta/passwall'
        saved = temp / 'rpcd/uci-0123/passwall'
        saved.parent.mkdir(parents=True, exist_ok=True)
        cli.unlink(missing_ok=True)
        saved.unlink(missing_ok=True)
        if scenario in ('cli', 'dirty'):
            (cli if scenario == 'cli' else saved).write_text('passwall.new_manual=acl_rule\n')
        run(stage, '1', scenario)
        got = (job / 'result').read_text().split()
        assert got == [phase, '1' if phase == 'enabled' else '0'], (scenario, got)
        expected = after if scenario in ('ok', 'late_socket', 'edit', 'late', 'pending') else before
        if scenario in ('busy', 'edit', 'late'):
            expected += edited
        assert (temp / 'passwall').read_text() == expected, scenario
        if scenario in ('pending', 'cli', 'dirty'):
            assert (saved if scenario == 'dirty' else cli).read_text() == 'passwall.new_manual=acl_rule\n'
        if scenario == 'acl_only':
            assert (temp / 'runtime').read_text() == (temp / 'acl').read_text()
        if scenario == 'ok':
            assert (temp / 'passwall').stat().st_mode & 0o777 == 0o600
    print('PASS 20 publication, activation, concurrent edit, DNS, ACL-only recovery and failure cases')


def scans():
    # Publish both providers on the same event loop as the wizard. A sync
    # re-entry here cannot receive either provider's response.
    sock = str(temp / 'bus')
    (temp / 'wireless').write_text("config wifi-device 'radio1'\n option type 'mtwifi'\n option band '5g'\n")
    code = rpc.replace("connect(null, 3)", f"connect('{sock}', 1)").replace('timer(7000,', 'timer(500,')
    assert "connect(null, 3)" not in code
    code += """
import { init, run, end } from 'uloop';
init();
let main = connect(ARGV[0], 1), mode = ARGV[1];
let mt = main.publish('luci.mtwifi', {getScanName:{args:{device:''},call: req => ({device:'ra0'})}});
let info = main.publish('iwinfo', {scan:{args:{device:''},call: req => {
    if (mode == 'failed') return {};
    return {results:mode == 'empty' ? [] : [{ssid:'Lab', channel:36, signal:-58, encryption:{enabled:true,wpa:[2]}}]};
}}});
assert(!!mt && !!info, 'publish');
let answer, req = {defer:() => true, reply: res => { answer = res; end(); }};
assert(methods.scan_wifi.call(req) === true, 'not deferred');
assert(methods.scan_wifi.call(req).error == 'busy', 'duplicate scan');
run();
if (mode == 'ok') assert(answer.ok && answer.results[0].ssid == 'Lab', 'provider ' + sprintf('%J', answer));
else if (mode == 'empty') assert(answer.ok && !length(answer.results), 'empty');
else assert(answer.error == (mode == 'slow' ? 'scan_timeout' : 'scan_failed'), 'fault');
"""
    (temp / 'acls').mkdir()
    bus = subprocess.Popen(['ubusd', '-A', str(temp / 'acls'), '-s', sock], cwd=temp)
    try:
        for _ in range(50):
            if (temp / 'bus').is_socket():
                break
            time.sleep(.02)
        assert (temp / 'bus').is_socket()
        for case in ('ok', 'empty', 'failed', 'slow'):
            test = code.replace('return scan_networks(radios);', 'sleep(1200); return scan_networks(radios);') if case == 'slow' else code
            run(test, sock, case)
    finally:
        bus.terminate()
        bus.wait(timeout=3)
    print('PASS same-loop scan, single-flight, empty, failed, timeout')


with tempfile.TemporaryDirectory() as space:
    temp = Path(space)
    job = temp / 'novax-job'
    (temp / 'delta').mkdir()
    requests()
    service_lock()
    transaction()
    scans()
