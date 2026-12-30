#!/usr/bin/env python3
"""Exercise only passive parsers and isolated in-memory transaction boundaries."""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
device = root / 'packages/luci-app-novax-devices/root/usr/share'
module = device / 'ucode/novax'
tests = root / 'tests'


def pure(path):
    script = path.read_text()
    return re.sub(r'^import .*$|^export ', '', script, flags=re.MULTILINE)


def check(name, script):
    with tempfile.TemporaryDirectory() as work:
        source = Path(work) / (name + '.uc')
        source.write_text(script)
        subprocess.run([*(sys.argv[1:] or [os.getenv('UCODE', 'ucode')]), str(source)], check=True)


check('inventory', pure(module / 'inventory.uc') + pure(module / 'policy.uc') + pure(tests / 'novax-devices.uc'))
rpc = pure(device / 'rpcd/ucode/luci.novax_devices')
rpc = rpc.replace("return {\n\t'luci.novax_devices':", "api = {\n\t'luci.novax_devices':")
rpc += "\napi = api['luci.novax_devices']; runChecks();\n"
passive = ''.join(pure(module / name) for name in ('inventory.uc', 'collect.uc', 'policy.uc')) + rpc
check('rpc', pure(tests / 'novax-rpc.uc') + passive.replace('time()', 'fakeTime()').replace('system(', 'fakeSystem('))
onboarding = root / 'packages/luci-app-onboarding/root/usr/share/rpcd/ucode/luci.onboarding'
plan = re.search(r'^function width_plan\(.*?^\}', onboarding.read_text(), re.MULTILINE | re.DOTALL)
check('width', plan.group() + '\n' + pure(tests / 'novax-width.uc'))
wizard = pure(onboarding).split("return { 'luci.onboarding': methods };")[0]
for name in ('set_root_password', 'launch', 'network_setup'):
    wizard = re.sub(rf'^function {name}\(.*?^\}}', '', wizard, flags=re.MULTILINE | re.DOTALL)
check('wireless', pure(tests / 'novax-wireless-rpc.uc') + wizard + '\nexercise(methods);')

# Optional check against the locked SDK files. This executes the unmodified
# converter logic. Only the native DAT token writer is simulated here.
if os.getenv('MTWIFI_SHARE'):
    share = Path(os.environ['MTWIFI_SHARE'])
    defs = (share / 'schema/mtwifi/dat-defs.json').read_text()
    converter = pure(share / 'ucode/mtwifi/converter.uc')
    cases = pure(tests / 'check-mtwifi.uc').replace(
        'for (let item in [', "for (let item in [\n\t['5g', 'EHT160', 'sae-mixed', 1, false, 'WPA2PSKMIXWPA3PSK', 'CCMP128', 3],")
    cases = cases.replace("let first = k =>", """assert(dat.AutoChannelSelect == '3' && dat.HT_BSSCoexistence == '1', 'ACS and coexistence');
    let first = k =>""")
    check('dat', 'const defs = ' + defs + r""";
function set_indexed_value(value, i, token) {
    let parts = split('' + (value || ''), ';');
    while (length(parts) <= i) push(parts, '');
    parts[i] = '' + token;
    return join(';', parts);
}
""" + converter + '\n' + cases)

# Replace the system boundary, retain all of unchanged/install/restart/check/rollback.
source = pure(device / 'novax-devices/apply.uc').split("let result = 'storage';")[0]
for original, replacement in {
    'system': 'fakeSystem', 'popen': 'fakePopen', 'sleep': 'fakeSleep', 'cursor': 'fakeCursor',
    'readfile': 'fakeRead', 'writefile': 'fakeWrite', 'access': 'fakeAccess', 'mkdir': 'fakeMkdir',
    'rename': 'fakeRename', 'unlink': 'fakeUnlink', 'collect': 'fakeCollect', 'stage': 'fakeStage',
    'plan': 'fakePlan', 'read_policy': 'fakeReadPolicy', 'running': 'fakeRunning'
}.items():
    source = re.sub(rf'\b{original}\(', replacement + '(', source)
endpoint = re.search(r'^function destination\(.*?^\}', pure(module / 'policy.uc'), re.MULTILINE | re.DOTALL)
check('transaction', pure(tests / 'novax-transaction.uc') + endpoint.group() + '\n' + source + r"""
for (let item in [ ['ok','applied',1], ['global','restored',2],
                   ['ppe-fail','restored',2], ['ct-fail','restored',2],
                   ['all-fail','restored',2], ['split-fail','restored',2], ['dns-fail','restored',2],
                   ['global-tcp','restored',2], ['global-udp','restored',2], ['udp-node','restored',2],
                   ['udp-global','restored',2], ['manual','restored',2], ['dns-stale','restored',2],
                   ['start-fail','restored',2], ['stop-fail','restored',1], ['restore-fail','verify',2],
                   ['failure','restored',2], ['missing-peer','restored',2], ['no-v6','restored',2],
                   ['concurrent','concurrent',1], ['dirty','changed',0] ]) {
    scenario = item[0];
    stops = syncs = reloads = 0;
    mem[systemFile] = originalConfig;
    mem[work + '/request'] = sprintf('%J', { id: 'target', mac: target, before: 'inherit', choice: 'route',
        route: scenario == 'all-fail' ? 'all' : scenario == 'split-fail' ? 'split' : 'follow' });
    let outcome = apply();
    assert(outcome == item[1] && reloads == item[2], scenario + ': ' + outcome);
    assert(mem[systemFile] == (scenario == 'ok' ? originalConfig + 'applied\n' :
        scenario == 'concurrent' ? 'unrelated changes' : originalConfig), 'file after ' + scenario);
}
print('PASS staged ACL >384 bytes, stop/start, fresh DNS, dual-stack global and peer TCP/UDP, manual ACL, rollback failure, concurrent edit, dirty UCI\n');
""")
