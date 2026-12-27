#!/usr/bin/env python3
"""Replay the locked PassWall package defaults with private, native UCI files."""
import os
import re
import shutil
import subprocess as sp
import sys
import tempfile
from pathlib import Path

base = Path(__file__).resolve().parents[1]
package = Path(sys.argv[1]).resolve()
source = base / "packages/luci-app-novax-devices/root/usr/share/ucode/novax"
defaults = (package / "etc/uci-defaults/luci-app-passwall").read_text()
assert "proxy_mode_preset=custom" in defaults and defaults.count("killall") == 1
with tempfile.TemporaryDirectory() as work:
    where = Path(work)
    cfg = where / "etc/config"
    cfg.mkdir(parents=True)
    for d in ("tmp", "delta", "bin", "override"):
        (where / d).mkdir()
    for cmd in ["grep", "awk", "head", "sed", "cp", "chmod", "mkdir", "rm", "tr", "cut", "uci"]:
        (where/"bin"/cmd).symlink_to(shutil.which(cmd))
    for file, text in (("dhcp", "config dnsmasq"), ("firewall", ""), ("uhttpd", "config uhttpd main")):
        (cfg/file).write_text(text+"\n")
    shutil.copytree(package/"usr/share/passwall", where/"usr/share/passwall")
    env = dict(os.environ, PATH=str(where/"bin"))
    # Every writable path belongs to the test. Never signal system rpcd.
    def run(script):
        script = re.sub(r"/(usr/share/passwall|etc|sbin/fw3|tmp)/?", lambda m: work+m.group(), script)
        assert not re.search(r'(?<!\w)/(?:usr|etc|sbin|tmp)/', script.replace(work+"/", "ROOT_"))
        preamble = """
uci() { command uci -c "$PWD/etc/config" -C "$PWD/override" -t "$PWD/delta" "$@"; }
killall() { :; }
"""
        sp.run(["/bin/bash", "--noprofile", "--norc", "-c", preamble + script],
               cwd=work, env=env, check=True, capture_output=True)
    run(defaults)
    run((base/"files-common/etc/uci-defaults/zz-novax-passwall").read_text())
    (where/"stage.uc").write_text("""
import { cursor } from 'uci';
import { inspect, stage, section } from 'novax.policy';
let c = cursor('etc/config', 'delta', 'override');
let m = '02:00:00:00:10:10', key = section(m);
function read() { return inspect(c, true, {}); }
assert(c.get('passwall', 'novax_auto', 'protocol') == '_urltest', 'managed URLTest');
assert(c.get('passwall', 'novax_auto', 'urltest_tolerance') == '15', 'selection tolerance');
assert(c.get('passwall', 'novax_auto', 'urltest_interrupt_exist_connections') == '0', 'retain established flows');
assert(c.get('passwall', 'novax_auto', 'novax_fastpath') == '1', 'managed group');
assert(c.get('passwall', '@global_forwarding[0]', 'udp_proxy_drop_ports') == '443', 'block proxied QUIC');
if (ARGV[0] == 'seed') {
    let rules = '@global_rules[0]';
    assert(c.get('passwall', rules, 'update_week_mode') == '1' &&
           c.get('passwall', rules, 'update_time_mode') == '5:20', 'weekly rules');
    for (let k in ['chnlist', 'gfwlist', 'chnroute', 'chnroute6', 'geoip', 'geosite'])
        assert(c.get('passwall', rules, k + '_update') == '1', 'managed list ' + k);
    c.delete('passwall', rules, 'update_week_mode');
    c.set('passwall', rules, 'geoip_update', '0');
    c.set('passwall', 'original', 'nodes');
    c.set('passwall', 'original', 'address', '192.0.2.2');
    c.set('passwall', 'original', 'port', '1080');
    c.set('passwall', 'original', 'type', 'sing-box');
    c.set('passwall', 'original', 'protocol', 'socks');
    c.commit('passwall');
    stage(c, read(), m, 'direct');
    c.delete('passwall', key, 'proxy_mode_preset');
    c.commit('passwall');
    assert(read().ours[m]=='direct', 'old format remains owned');
} else if (ARGV[0] == 'replace') {
    assert(!c.get('passwall', '@global_rules[0]', 'update_week_mode') &&
           c.get('passwall', '@global_rules[0]', 'geoip_update') == '0', 'retain opt-out');
    assert(c.get('passwall', key, 'proxy_mode_preset') == 'custom', 'defaults replay');
    assert(read().ours[m]=='direct', 'ownership after package defaults');
    stage(c, read(), m, 'original');
    assert(c.get('passwall', key, 'proxy_mode_preset') == 'custom', 'canonical preset');
} else {
    assert(read().ours[m]=='original', 'node still owned');
    stage(c, read(), m, 'inherit');
    assert(!c.get('passwall', key) && c.get('passwall','original','port')=='1080', 'revoke only our ACL');
}
""")
    for mode in ("seed", "replace", "delete"):
        if mode != "seed":
            run(defaults)
        sp.run(["ucode", "-L", str(source.parent/"*.uc"), "stage.uc", mode], cwd=work, check=True)
print("PASS native UCI, package defaults twice, legacy/direct/node/inherit, preserved peer")
