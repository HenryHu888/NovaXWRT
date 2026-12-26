#!/usr/bin/env python3
"""Exercise the shipped ucode with native UCI in an isolated temporary directory."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
rpc = (root / "packages/luci-app-onboarding/root/usr/share/rpcd/ucode/luci.onboarding").read_text()
dns = (root / "packages/luci-app-v6dns-policy/root/usr/share/v6dns-policy/gen-config.uc").read_text()
ucode = ["ucode"]
if os.getenv("UCODE_LIB"):
    ucode.extend(["-L", os.environ["UCODE_LIB"] + "/*.so"])


def run(script, *args):
    path = temp / "test.uc"
    path.write_text(script.replace("cursor()", f"cursor('{temp}', '{temp}/delta')"))
    subprocess.run([*ucode, str(path), *args], check=True, cwd=temp)


with tempfile.TemporaryDirectory() as space:
    temp = Path(space)
    (temp / "delta").mkdir()
    (temp / "network").write_text("""config interface 'lan'
 option proto 'static'
 option ipaddr '192.0.2.1'
 option netmask '255.255.255.0'
config interface 'wan'
 option device 'eth1'
 option proto 'dhcp'
config interface 'wan6'
 option device '@wan'
 option proto 'dhcpv6'
""")
    (temp / "firewall").write_text("config zone 'uplink'\n option name 'wan'\n list network 'wan'\n list network 'wan6'\n")
    (temp / "dhcp").write_text("config dhcp 'lan'\n option interface 'lan'\n")
    (temp / "onboarding").write_text("config onboarding 'config'\n option completed '0'\n")
    (temp / "v6dns_policy").write_text("config global 'global'\n option enabled '1'\n")
    (temp / "wireless").write_text("")
    (temp / "regions").write_text('{"COUNTRY_REGIONS":{"CN":[1,0],"DB":[0,0]}}')
    # No system calls, live paths, credential writes or network probes during apply.
    rpc = rpc.replace("/usr/share/schema/mtwifi/dat-defs.json", str(temp / "regions"))
    rpc = rpc.replace("/var/run/novax-", str(temp / "novax-")).replace('let ub = connect();', 'let ub = null;')
    rpc = rpc.replace("function set_root_password(pwd) {", "function set_root_password(pwd) { return { ok: true };")
    rpc = rpc.replace("function launch(action, data) {", """let launched = [];
function launch(action, data) { push(launched, action); return { ok: true };""")
    rpc = rpc.split("return { 'luci.onboarding': methods };")[0]
    run(rpc + r"""
import { writefile } from 'fs';
function apply(a) {
  return methods.apply.call({ args: { admin_password: 'offline-demo', ...a } });
}
function get(config, section, option) { return cursor().get(config, section, option); }
assert(!methods.check_network.call().ok, 'probe blocked before setup');
assert(!methods.subscribe_passwall.call({ args: {} }).ok, 'import blocked before setup');
assert(!apply({ wan_mode: 'static', static_ip: '198.51.100.3', static_netmask: '255.0.255.0', static_gateway: '198.51.100.1' }).ok, 'netmask');
assert(!apply({ wan_mode: 'static', static_ip: '198.51.100.3', static_netmask: '255.255.255.0', static_gateway: '192.0.2.1' }).ok, 'gateway');
assert(!apply({ wan_mode: 'pppoe', pppoe_user: 'test' }).ok, 'missing password');
assert(!length(launched), 'no reload on validation error');
assert(apply({ wan_mode: 'pppoe', pppoe_user: 'lab', pppoe_pass: 'offline-demo' }).ok, 'pppoe');
assert(get('network','wan','ipv6') == '1' && get('network','wan6','device') == '@wan', 'single dhcpv6');
assert(get('onboarding','config','completed') == '1' && launched[0] == 'apply', 'offline persistence');
assert(!methods.subscribe_passwall.call({ args: {} }).ok, 'import needs fresh check');
assert(apply({ wan_mode: 'static', static_ip: '198.51.100.3', static_netmask: '255.255.255.0', static_gateway: '198.51.100.1' }).ok, 'static');
assert(!get('network','wan','password'), 'stale PPP credentials');
let fixed = { wan_mode:'static', static_ip:'198.51.100.3', static_netmask:'255.255.255.0', static_gateway:'198.51.100.1' };
assert(apply({ ...fixed, static_dns:'192.0.2.53' }).ok, 'custom DNS');
let extra = cursor();
extra.set('network', 'wan', 'dns', ['192.0.2.53', '192.0.2.54']);
extra.commit('network');
let dns = methods.get_state.call({ args:{} }).wan.static_dns;
assert(length(dns) == 2 && apply({ ...fixed, static_dns:join(' ',dns), keep_static_dns:true }).ok, 'read and resave DNS');
assert(join(' ',get('network','wan','dns')) == '192.0.2.53 192.0.2.54', 'keep full list');
assert(apply({ ...fixed, static_dns:'' }).ok && get('network','wan','dns')[0] == fixed.static_gateway, 'explicit gateway');
assert(apply({ wan_mode: 'bypass', bypass_ip: '192.0.2.2', bypass_gateway: '192.0.2.254' }).ok, 'side router');
assert(get('dhcp','lan','ignore') == '1' && get('network','wan6','disabled') == '1', 'side services');
assert(apply({ wan_mode: 'dhcp' }).ok && !get('dhcp','lan','ignore') && !get('network','wan','ipaddr'), 'restore DHCP');
assert(get('network','lan','ipaddr') == '192.0.2.1' && !get('network','wan6','disabled'), 'restore LAN/wan6');
writefile('wireless', "config wifi-device 'radio0'\n option type 'mtwifi'\n option band '2g'\n option disabled '1'\nconfig wifi-device 'radio1'\n option type 'mtwifi'\n option band '5g'\n option disabled '1'\n");
let a = { wan_mode: 'dhcp', wifi_profile: 'split', wifi_ssid: 'Lab-5', wifi_ssid_2g: 'Lab-2',
          wifi_password: 'offline-demo', country: 'CN', wifi_iot_enabled: true, wifi_iot_ssid: 'Lab-IoT' };
assert(!apply({ ...a, wifi_password: '' }).ok && !apply({ ...a, country: 'DB' }).ok, 'closed by default');
assert(methods.scan_wifi.call({}).error == 'radio_off' && !get('wireless','default_radio1','ssid'), 'passive first boot');
let init = cursor();
for (let id in ['radio0','radio1']) {
  init.set('wireless','default_'+id,'wifi-iface');
  set_options(init, 'wireless','default_'+id,{mode:'ap',device:id,network:'lan',disabled:'1',encryption:'sae-mixed',
    ssid:id=='radio0'?'NovaXWRT-2.4G':'NovaXWRT-5G',ieee80211w:'1',sae_pwe:'2'});
}
init.commit('wireless');
assert(apply(a).ok, 'split');
function untouched(opts, reason) {
  let files = ['wireless','network','firewall','dhcp','onboarding'], old = map(files, f => readfile(f)), n = length(launched);
  let result = apply(opts);
  assert(!result.ok && result.error == reason && length(launched) == n, reason + ' got ' + result.error);
  for (let i = 0; i < length(files); i++) assert(old[i] === readfile(files[i]), 'changed ' + files[i]);
}
let owned = readfile('wireless');
for (let settings in [{network:'guest', isolate:'1', hidden:'1'}, {isolate:'1'}, {hidden:'1'}, {novax_owner:null}]) {
  let c = cursor();
  set_options(c, 'wireless','default_radio1', settings);
  c.commit('wireless');
  untouched({ ...a, wifi_ssid:'Changed', wifi_width:'keep' }, 'ap_conflict');
  untouched({ ...a, wifi_profile:'mlo' }, 'ap_conflict');
  assert(apply({wan_mode:'dhcp', wifi_profile:'keep'}).ok, 'keep guest');
  writefile('wireless', owned);
}
writefile('wireless', owned + "config wifi-iface 'novax_custom'\n option mode 'ap'\n option device 'radio1'\n option network 'guest'\n option isolate '1'\n");
assert(apply({ ...a, wifi_ssid:'Updated',wifi_width:'keep' }).ok, 'rename own AP');
assert(get('wireless','novax_custom','isolate') == '1' && get('wireless','novax_custom','network') == 'guest', 'preserve foreign AP');
assert(get('wireless','default_radio0','encryption') == 'sae-mixed' && get('wireless','default_radio1','ieee80211w') == '1', 'transition');
assert(get('wireless','novax_iot','encryption') == 'psk2' && get('wireless','radio0','htmode') == 'EHT20', 'IoT');
assert(apply({ ...a, wifi_profile: 'mlo', wifi_iot_enabled: false }).ok, 'mlo');
assert(!get('wireless','default_radio0','ssid') && get('wireless','default_mlo','mlo') == '1' && length(get('wireless','default_mlo','device')) == 2, 'mld members');
assert(get('wireless','default_mlo','ieee80211w') == '2' && get('wireless','radio1','htmode') == 'EHT160', 'mlo security');
let relay = { ...a, wan_mode:'wisp', wisp_radio:'radio1', wisp_ssid:'Lab', wisp_key:'offline-demo', wisp_encryption:'psk2' };
untouched({ ...relay, wifi_profile:'keep', wifi_width:'keep' }, 'relay');
untouched({ ...relay, wifi_profile:'keep', wifi_width:'auto', wisp_radio:'radio0' }, 'relay');
untouched({ ...relay, wifi_width:'keep' }, 'relay');
assert(apply({ ...a, wan_mode: 'wisp', wifi_width: 'auto', wisp_radio: 'radio1', wisp_ssid: 'Lab', wisp_key: 'offline-demo', wisp_encryption: 'psk2' }).ok, 'wisp');
assert(get('network','wan','disabled') == '1' && get('network','wwan6','device') == '@wwan', 'wisp uplink');
assert(get('wireless','radio1','htmode') == 'EHT80', 'relay width');
assert(apply({ ...relay, wifi_profile:'keep',wifi_width:'keep',wisp_key:'' }).ok &&
  get('wireless','onboarding_wisp','key') == 'offline-demo', 'WISP resave');
assert(apply({ ...a, wifi_profile:'mlo',wifi_width:'auto' }).ok && !get('network','wwan6','proto'), 'leave WISP into MLO');
assert(apply({ ...relay, wifi_width:'80' }).ok, 'return to WISP');
assert(apply({wan_mode:'dhcp', wifi_profile:'keep'}).ok && !get('network','wwan6','proto') && !get('network','wan','disabled'), 'leave wisp');
let station = cursor();
station.set('wireless','other_sta','wifi-iface');
set_options(station,'wireless','other_sta',{mode:'sta',device:'radio1',network:'upstream'});
set_options(station,'wireless','radio1',{htmode:'EHT160',channel:'149'});
station.commit('wireless');
untouched({ ...a, wifi_profile:'mlo',wifi_width:'auto' }, 'relay');
untouched({ ...a, wifi_profile:'keep',wifi_width:'keep' }, 'relay');
untouched({ ...a, wifi_profile:'keep',wifi_width:'80' }, 'relay');
assert(apply({ ...a, wifi_profile:'keep',wifi_width:'auto' }).ok && get('wireless','radio1','htmode') == 'EHT80' &&
  get('wireless','radio1','channel') == 'auto', 'other shared STA');
assert(!get('firewall','uplink','fullcone') && get('firewall','uplink','masq') == '1' && get('firewall','uplink','masq6') == '1', 'masquerade');
assert(length(filter(launched, s => s != 'apply' && s != 'wifi')) == 0, 'no downloads');
print('PASS native UCI offline, DHCP, PPPoE, static, bypass, WISP, split, MLO, IoT, import gate\n');
""")
    (temp / "passwall").write_text("""config global
 option chn_list 'direct'
 option use_gfw_list '1'
config nodes 'pool'
 option protocol '_urltest'
config nodes 'host'
 option address 'Edge.EXAMPLE.org.'
 option download_address 'download.example.org'
 option tls_serverName 'sni.example.org'
config nodes 'ip'
 option address '192.0.2.9'
config nodes 'ip6'
 option address '3fff::1'
config subscribe_list
 option url 'https://ignored.example.org/path'
""")
    with (temp / "v6dns_policy").open("a") as f:
        f.write("""config forward
 option domain 'explicit.example.org'
 option target_type 'passwall_proxy'
config whitelist_domain
 option domain 'dual.example.org'
 option enabled '1'
config whitelist_domain
 option domain 'disabled.example.org'
 option enabled '0'
""")
    for active in (False, True):
        stage = temp / ("proxy" if active else "direct")
        run(dns, str(stage), str(int(active)), "1070")
        yaml = (stage / "mosdns-v6dns.yaml").read_text()
        assert 'udp://' not in yaml and 'geosite_' not in yaml and 'insecure' not in yaml
        assert yaml.count('share_doh: true') == (4 if active else 2)
        assert ("socks5:" in yaml) == active
        assert ("exec: reject 2" in yaml) != active
        assert (stage/'rules/ipv6_allowed_domains.txt').read_text() == 'domain:dual.example.org\n'
        assert (stage/'rules/proxy_endpoints.txt').read_text() == ('full:edge.example.org\n' if active else '')
        def plugin(tag):
            return yaml.split("  - tag: " + tag + "\n", 1)[1].split("  - tag: ", 1)[0]
        policy = plugin("policy")
        assert "qtype 28" in policy and "qtype 64 65" in policy and "qtype 1 64 65" in policy
        assert "ipv6_allow_dyn" in yaml and "dump_file" not in yaml
        assert yaml.count("coalesce_misses: true") == (2 if active else 1)
        assert yaml.count('listen: "127.0.0.1:5335"') == 2
        assert plugin("main_sequence").index("jump policy") < plugin("main_sequence").index("goto ")
        for route, upstream in [("domestic", "domestic_doh"), ("proxy", "overseas_proxy")]:
            if route == "proxy" and not active:
                continue
            chain = plugin(route + "_route")
            assert chain.count("exec: $upstream_") == 1
            assert chain.index("$" + route + "_cache") < chain.index("!has_resp") < chain.index("$upstream_" + upstream) < chain.index("$record_ipv6_allow_dyn")
        if active:
            assert 'socks5: "127.0.0.1:1070"' in plugin("upstream_overseas_proxy")
            assert "socks5:" not in plugin("upstream_domestic_doh")
            assert policy.index("qname $fwd_dom_1") < policy.index("qname $proxy_endpoints") < policy.index("qtype 1 28") < policy.index("goto domestic_route")
            assert "qname $chnlist" in plugin("main_sequence") and plugin("main_sequence").endswith("goto proxy_route\n")
            for entry, port, route in [("china", 5336, "domestic"), ("trust", 5337, "proxy")]:
                assert yaml.count(f'listen: "127.0.0.1:{port}"') == 2
                assert plugin(entry + "_sequence").endswith(f"jump policy\n      - exec: goto {route}_route\n")
        else:
            assert "5336" not in yaml and "5337" not in yaml and "proxy_route" not in yaml
    print("PASS encrypted split, cache isolation, exact bootstrap, forwarding and IPv6 policy")
