#!/usr/bin/env python3
"""Exercise the shipped ucode with native UCI in an isolated temporary directory."""
import json
import os
import subprocess
import tempfile
from pathlib import Path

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
assert(get('network','wan','peerdns') == '0', 'ignore wan peer DNS');
assert(get('network','wan6','peerdns') == '0', 'ignore wan6 peer DNS');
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
assert(apply({ ...fixed, static_dns:'' }).ok && !get('network','wan','dns'), 'no implicit gateway DNS');
assert(apply({ wan_mode: 'bypass', bypass_ip: '192.0.2.2', bypass_gateway: '192.0.2.254' }).ok, 'side router');
assert(get('dhcp','lan','ignore') == '1' && get('network','wan6','disabled') == '1', 'side services');
assert(get('network','lan','peerdns') == '0', 'ignore lan peer DNS');
assert(!get('network','lan','dns'), 'no implicit side router DNS');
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
    ssid:id=='radio0'?'XWRT-2.4G':'XWRT-5G',ieee80211w:'1',sae_pwe:'2'});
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
assert(get('network','wwan','peerdns') == '0', 'ignore wwan peer DNS');
assert(get('network','wwan6','peerdns') == '0', 'ignore wwan6 peer DNS');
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
assert(!get('firewall','uplink','fullcone') && get('firewall','uplink','masq') == '1' && !get('firewall','uplink','masq6'), 'IPv4 masquerade only');
assert(get('dhcp','lan','prefix_filter') == 'fc00::/7' && get('dhcp','lan','ra_default') == '0' &&
       get('dhcp','lan','dhcpv6_pd') == '0' && get('network','wan6','reqprefix') == '60' &&
       !get('network','lan','ip6class'), 'global ULA only and delegated LAN prefix');
assert(length(filter(launched, s => s != 'apply' && s != 'wifi')) == 0, 'no downloads');
print('PASS native UCI offline, DHCP, PPPoE, static, bypass, WISP, split, MLO, IoT, import gate\n');
""")
    dns = dns.replace("/etc/passwall/rules/", str(temp) + "/")
    (temp / "direct_host").write_text(".Direct.Audit.CN.\n#ignore.cn\n")
    (temp / "proxy_host").write_text("*.remote.audit.cn\nremote.audit.cn\ngeosite:unexpanded\n")
    (temp / "block_host").write_text("disabled.audit.cn\n")
    (temp / "passwall").write_text("""config global
 option chn_list 'direct'
 option use_gfw_list '1'
 option use_direct_list '1'
 option use_proxy_list '1'
 option use_block_list '0'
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
    # Fresh installs and factory resets use the package's actual /etc/config file.
    config = temp / "v6dns_policy"
    original_global = config.read_text()
    factory = (root / "packages/luci-app-v6dns-policy/root/etc/config/v6dns_policy").read_text()
    selector = "option doh_profile 'isp_first'"
    assert factory.count("option doh_profile") == 1 and selector in factory

    def render_policy(settings, label, active):
        config.write_text(settings)
        stage = temp / f"{label}_{int(active)}"
        run(dns, str(stage), str(int(active)), "1070")
        return (stage / "mosdns-v6dns.yaml").read_text()

    for active in (False, True):
        shipped = render_policy(factory, "factory", active)
        assert shipped.count("idle_timeout: 300") == (4 if active else 2)
        assert shipped.count("xwrt_isp: true") == int(active)
        assert shipped.count("failover_ms: 60") == int(active) and "hedge_ms:" not in shipped
        assert shipped.count("failover_ms: 150") == 1
        assert shipped.count('dial_fallback6: ["[2400:3200::1]:443", "[2400:3200:baba::1]:443"]') == 1
        assert render_policy(factory.replace(selector, ""), "missing", active) == shipped
        for choice, delay in (("standard", 20), ("adaptive", 45)):
            retained = render_policy(factory.replace(selector, f"option doh_profile '{choice}'"), choice, active)
            assert "xwrt_isp:" not in retained and "failover_ms: 60" not in retained and "dial_fallback6:" not in retained
            assert retained.count(f"hedge_ms: {delay}") == int(active)
            idle = 90 if choice == "standard" else 300
            assert retained.count(f"idle_timeout: {idle}") == (4 if active else 2)
    print("PASS factory and missing profiles select K, explicit A and I remain encrypted")

    # Exercise the rest of the original encrypted profile and its policy rules.
    config.write_text(original_global)
    with config.open("a") as f:
        f.write("""config forward
 option domain 'explicit.example.org'
 option target_type 'passwall_proxy'
 option allow_aaaa '1'
config override
 option domain 'override.example.org'
 option record_type 'AAAA'
 option target_ip '2001:db8:ee::1'
 option allow_fw_ipv6 '1'
 option block_other_family '1'
config whitelist_ip6
 option cidr '2001:db8:ff::/64'
config whitelist_domain
 option domain 'dual.example.org'
 option enabled '1'
 option force_ipv6 '1'
config whitelist_domain
 option domain 'disabled.example.org'
 option enabled '0'
""")
    good = config.read_text()
    config.write_text(good.replace("option enabled '1'", "option enabled '1'\n option doh_profile 'standard'", 1))
    for active in (False, True):
        stage = temp / ("proxy" if active else "direct")
        run(dns, str(stage), str(int(active)), "1070")
        yaml = (stage / "mosdns-v6dns.yaml").read_text()
        assert 'udp://' not in yaml and 'geosite_' not in yaml and 'insecure' not in yaml
        assert 'xwrt_isp' not in yaml and 'isp_exclude' not in yaml
        assert yaml.count('share_doh: true') == (4 if active else 2)
        assert ("socks5:" in yaml) == active
        assert ("exec: reject 2" in yaml) != active
        assert (stage/'rules/ipv6_allowed_domains.txt').read_text() == 'domain:dual.example.org\n'
        assert (stage/'rules/force_ipv6_domains.txt').read_text() == 'domain:dual.example.org\n'
        assert (stage/'static_ip6.nft').read_text() == ('flush set inet xwrt ipv6_allow_static\n'
            'add element inet xwrt ipv6_allow_static { 2001:db8:ff::/64 }\n'
            'flush set inet xwrt hijack_dns\nflush set inet xwrt block_dot\n'
            'add element inet xwrt hijack_dns { 53 }\nadd element inet xwrt block_dot { 853 }\n')
        assert (stage/'rules/proxy_endpoints.txt').read_text() == ('full:edge.example.org\n' if active else '')

        def plugin(tag, source=yaml):
            return source.split("  - tag: " + tag + "\n", 1)[1].split("  - tag: ", 1)[0]

        policy = plugin("policy")
        assert "qtype 28" in policy and "black_hole 2001:db8:ee::1" in policy
        assert "mark 6006" in policy and "qname $ipv6_allowed_domains" in policy and "qtype 1 64 65" in policy
        guard = plugin("ipv6_policy")
        assert "type: xwrt_ipv6" in guard and "allowed: ipv6_allowed_domains" in guard and "forced: force_ipv6_domains" in guard
        assert json.loads(guard.split("hosts:", 1)[1].splitlines()[0]) == ["dual.example.org"]
        assert "exec: nftset" not in yaml and "dump_file" not in yaml
        for entry in (["main", "china", "trust"] if active else ["main"]):
            listener = plugin(entry + "_sequence")
            assert listener.index(f"$ipv6_policy {entry}_sequence") < listener.index("jump policy") < listener.index("goto ")
        domestic = plugin("upstream_domestic_doh")
        assert yaml.count("failover_ms:") == 1 and "failover_ms: 150" in domestic
        assert yaml.count("hedge_ms:") == int(active) and "hedge_ms:" not in domestic
        assert domestic.index('addr: "https://dns.alidns.com/dns-query"') < domestic.index('dial_addr: "223.5.5.5:443"') < \
            domestic.index('addr: "https://1.12.12.12/dns-query"') < domestic.index('dial_addr: "1.12.12.12:443"')
        for flag in ("coalesce_misses: true", "prefetch_on_hit: true"):
            assert yaml.count(flag) == (2 if active else 1)
        assert "insecure_skip_verify" not in yaml
        assert "udp://" not in yaml
        assert yaml.count('listen: "127.0.0.1:5335"') == 2
        assert plugin("main_sequence").index("jump policy") < plugin("main_sequence").index("goto ")
        for route, upstream in [("domestic", "domestic_doh"), ("proxy", "overseas_proxy")]:
            if route == "proxy" and not active:
                continue
            chain = plugin(route + "_route")
            assert chain.count("exec: $upstream_") == 1
            assert chain.index("$" + route + "_cache") < chain.index("!has_resp") < chain.index("$upstream_" + upstream)
        if active:
            assert 'socks5: "127.0.0.1:1070"' in plugin("upstream_overseas_proxy")
            assert "socks5:" not in plugin("upstream_domestic_doh")
            assert policy.index("qname domain:explicit.example.org") < policy.index("qname $proxy_endpoints") < policy.index("qtype 1 28") < policy.index("goto domestic_route")
            main = plugin("main_sequence")
            assert main.index("jump policy") < main.index("qname $user_direct") < main.index("qname $user_proxy")
            assert main.index("qname $user_proxy") < main.index("qname $gfwlist") < main.index("qname $chnlist")
            assert main.endswith("goto proxy_route\n") and "user_block" not in yaml
            assert (stage / "rules/user_direct").read_text() == "domain:direct.audit.cn\n"
            assert (stage / "rules/user_proxy").read_text() == "domain:remote.audit.cn\n"
            for entry, port, route in [("china", 5336, "domestic"), ("trust", 5337, "proxy")]:
                assert yaml.count(f'listen: "127.0.0.1:{port}"') == 2
                assert plugin(entry + "_sequence").endswith(f"jump policy\n      - exec: goto {route}_route\n")
        else:
            assert "5336" not in yaml and "5337" not in yaml and "proxy_route" not in yaml
    print("PASS encrypted split, cache isolation, exact bootstrap, forwarding and IPv6 policy")

    def generate(extra, name="custom", active="1", port="1070"):
        config.write_text(good + extra)
        path = temp / name
        run(dns, str(path), active, port)
        return (path / "mosdns-v6dns.yaml").read_text()

    custom = """config forward
 option domain 'manual.example.org'
 option target_type 'custom'
 option upstream 'https://dns.example.org:444/dns-query'
"""
    for ip, dial in (("192.0.2.53", "192.0.2.53:444"), ("2001:db8::53", "[2001:db8::53]:444")):
        yaml = generate(custom + f" option dial_ip '{ip}'\n")
        assert f'dial_addr: "{dial}"' in yaml
        assert 'addr: "https://dns.example.org:444/dns-query"' in yaml
        assert 'exec: goto custom_2' in yaml
    pinned = custom + " option dial_ip '192.0.2.1'\n"
    yaml = generate(pinned + pinned.replace('manual.example.org', 'two.example.org'))
    assert yaml.count('goto custom_2_route') == 2 and yaml.count('192.0.2.1:444') == 1
    assert 'tag: custom_2_cache' in yaml
    yaml = generate(pinned + pinned.replace('manual.example.org', 'two.example.org').replace('192.0.2.1', '192.0.2.2'))
    assert 'tag: custom_2_cache' in yaml and 'tag: custom_3_cache' in yaml
    sizes = [int(line.split(':')[1]) for line in yaml.splitlines() if line.strip().startswith('size:')]
    assert min(sizes) >= 64 and sum(sizes) <= 16384
    yaml = generate(custom.replace('dns.example.org', 'DoH.Example.Org') + " option dial_ip '192.0.2.55'\n")
    assert 'dial_addr: "192.0.2.55:444"' in yaml
    yaml = generate(custom.replace('dns.example.org', '[2001:db8::1]'))
    assert 'dial_addr: "[2001:db8::1]:444"' in yaml

    # Exercise K and preserve explicit DoH routes, including keywords.
    original = good
    pw = (temp / "passwall").read_text()
    manual = ("config forward\n option match_type 'keyword'\n option domain 'manual'\n"
              " option target_type 'domestic_doh'\n")
    for profile in ("standard", "adaptive", "isp_first"):
        good = original.replace("option enabled '1'", f"option enabled '1'\n option doh_profile '{profile}'", 1)
        yaml = generate(manual + pinned, name=profile)
        domestic = plugin("upstream_domestic_doh", yaml)
        proxy = plugin("upstream_overseas_proxy", yaml)
        assert "failover_ms: 150" in domestic and "socks5:" not in domestic
        assert 'socks5: "127.0.0.1:1070"' in proxy and "xwrt_isp" not in proxy
        assert "xwrt_isp" not in plugin("custom_3_doh", yaml)
        assert "idle_timeout: 90" in plugin("custom_3_doh", yaml)
        if profile == "isp_first":
            assert yaml.count("xwrt_isp: true") == 1 and "xwrt_isp: true" in domestic
            assert yaml.count("dial_fallback6:") == 1 and "dial_fallback6:" in domestic
            assert "failover_ms: 60" in proxy and "hedge_ms" not in yaml
            assert yaml.count("idle_timeout: 300") == 4
            assert "keyword:manual" in plugin("isp_exclude", yaml)
            assert "domain:manual.example.org" in plugin("isp_exclude", yaml)
            assert "xwrt_isp" not in generate("", "without_proxy", active="0")
            for key, value, suffix in (("use_gfw_list", "1", "0"), ("chn_list", "direct", "proxy")):
                (temp / "passwall").write_text(pw.replace(f"option {key} '{value}'", f"option {key} '{suffix}'"))
                assert "xwrt_isp" not in generate("", "without_" + key)
            (temp / "passwall").write_text(pw)
            good = good.replace("option enabled '1'", "option enabled '0'", 1)
            assert "xwrt_isp" not in generate("", "without_management")
        else:
            assert "xwrt_isp" not in yaml and "isp_exclude" not in yaml
            assert ("hedge_ms: 45" if profile == "adaptive" else "hedge_ms: 20") in proxy
    good = original
    print("PASS K requires the managed split, excludes explicit routes and preserves encrypted profiles")

    for rule in [custom, *(custom.replace('https://dns.example.org:444/dns-query', u) for u in (
        'https://192.0.2.53/dns-%xx', '192.0.2.53', 'udp://192.0.2.53', 'tcp://192.0.2.53', 'https://host.invalid:65536/dns-query',
        'https://127.0.0.1:0/dns-query', 'https://1.2.3.456/dns-query')),
        custom.replace('dns.example.org', '-host.example.org') + " option dial_ip '192.0.2.55'\n",
        "config forward\n option domain 'test.org'\n option target_type 'typo'\n",
        "config whitelist_ip6\n option cidr 'bad::beef::bad'\n",
        "config whitelist_ip6\n option cidr '2001:db8::1/129'\n",
        "config override\n option domain 'test.org'\n option target_ip '::text'\n",
        "config override\n option domain 'test.org'\n option record_type 'A'\n option target_ip '10.0.0.256'\n"]:
        config.write_text(good + rule)
        result = subprocess.run([*ucode, str(temp/"test.uc"), str(temp/"bad"), "1", "1070"],
                                capture_output=True, cwd=temp, check=False)
        assert result.returncode != 0 and not (temp/"bad/mosdns-v6dns.yaml").exists(), rule
    for key, value in [('mosdns_port', n) for n in [53, 1070, 5336, 5337, 9091, 15353, 65536]] + [
            ('cache_size', 9999999), ('lazy_cache_ttl', -1), ('cache_size', 'NaN'), ('doh_profile', 'typo')]:
        config.write_text(good.replace("option enabled '1'", f"option enabled '1'\n option {key} '{value}'", 1))
        result = subprocess.run([*ucode, str(temp/"test.uc"), str(temp/"bad"), "1", "1070"],
                                capture_output=True, cwd=temp, check=False)
        assert result.returncode != 0 and not (temp/"bad/mosdns-v6dns.yaml").exists(), (key, value)
    print('PASS numeric DoH dial addresses, plaintext rejection, ports, bounds and IPv6 validation')
