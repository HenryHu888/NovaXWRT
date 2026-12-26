#!/usr/bin/ucode
'use strict';

import { readfile, writefile, mkdir, stat } from 'fs';
import { cursor } from 'uci';

let stage_dir = ARGV[0] || '/tmp/v6dns-policy.stage';
let passwall_active = (ARGV[1] === '1');
let passwall_port = ARGV[2] || '1070';

function yaml_str(s) {
	let v = replace(`${s || ''}`, /\\/g, '\\\\');
	v = replace(v, /"/g, '\\"');
	return `"${v}"`;
}

function clean_domain(d) {
	let v = lc(trim(`${d || ''}`));
	v = replace(v, /^\.+|\.+$/g, '');
	if (!length(v) || !match(v, /^[a-z0-9._-]+$/))
		return null;
	return v;
}

function is_ipv4(ip) {
	return !!match(`${ip || ''}`, /^([0-9]{1,3}\.){3}[0-9]{1,3}$/);
}

function is_ipv6(ip) {
	return !!match(`${ip || ''}`, /^[0-9a-fA-F:]+$/) && index(`${ip || ''}`, ':') >= 0;
}

function is_ipv6_cidr(cidr) {
	return !!match(`${cidr || ''}`, /^[0-9a-fA-F:]+(\/([0-9]|[1-9][0-9]|1[01][0-9]|12[0-8]))?$/) && index(`${cidr || ''}`, ':') >= 0;
}

function rule_expr(match_type, domain) {
	if (match_type === 'full')
		return `full:${domain}`;
	if (match_type === 'keyword')
		return `keyword:${domain}`;
	return `domain:${domain}`;
}

function ensure_file(path) {
	if (!stat(path))
		writefile(path, '');
}

let cur = cursor();
cur.load('v6dns_policy');

let mosdns_port = cur.get('v6dns_policy', 'global', 'mosdns_port') || '5335';
if (!match(mosdns_port, /^[0-9]+$/))
	mosdns_port = '5335';

let cache_size = int(cur.get('v6dns_policy', 'global', 'cache_size') || '16384');
if (cache_size < 1024)
	cache_size = 16384;

let lazy_ttl = int(cur.get('v6dns_policy', 'global', 'lazy_cache_ttl') || '86400');
if (lazy_ttl < 60)
	lazy_ttl = 86400;

mkdir(stage_dir, 0755);
mkdir(`${stage_dir}/rules`, 0755);

// Ensure geosite/geoip text files exist so mosdns never fails on missing files.
mkdir('/var/mosdns', 0755);
ensure_file('/var/mosdns/geosite_cn.txt');
ensure_file('/var/mosdns/geosite_geolocation-!cn.txt');
ensure_file('/var/mosdns/geoip_cn.txt');

let overrides = [];
let forwards = [];
let allow_aaaa_rules = [];
let force_ipv6_rules = [];
let static_ip6_entries = [];
let rebind_domains = [];

// Tab 2: Forced DNS records
cur.foreach('v6dns_policy', 'override', function(s) {
	if ((s.enabled ?? '1') !== '1')
		return;
	let dom = clean_domain(s.domain);
	if (!dom)
		return;
	let rtype = uc(trim(s.record_type || 'AAAA'));
	let ip = trim(s.target_ip || '');
	if (rtype === 'AAAA' && !is_ipv6(ip))
		return;
	if (rtype === 'A' && !is_ipv4(ip))
		return;
	if (rtype !== 'A' && rtype !== 'AAAA')
		return;

	let mtype = (s.match_type === 'domain') ? 'domain' : 'full';
	let block_other = (s.block_other_family === '1');
	let allow_fw = (s.allow_fw_ipv6 ?? (rtype === 'AAAA' ? '1' : '0')) === '1';

	push(overrides, {
		idx: length(overrides) + 1,
		match_type: mtype,
		domain: dom,
		expr: rule_expr(mtype, dom),
		record_type: rtype,
		target_ip: ip,
		block_other: block_other,
		allow_fw: allow_fw
	});

	if (rtype === 'AAAA' && allow_fw)
		push(static_ip6_entries, `${ip}/128`);
});

// Tab 3: Custom DNS forwards
cur.foreach('v6dns_policy', 'forward', function(s) {
	if ((s.enabled ?? '1') !== '1')
		return;
	let dom = clean_domain(s.domain);
	if (!dom)
		return;
	let mtype = s.match_type || 'domain';
	if (mtype !== 'domain' && mtype !== 'full' && mtype !== 'keyword')
		mtype = 'domain';
	let ttype = s.target_type || 'domestic_doh';
	let upstream = trim(s.upstream || '');
	if (ttype === 'custom' && !length(upstream))
		return;

	let allow_aaaa = (s.allow_aaaa === '1');
	let allow_private = (s.allow_private === '1');

	let expr = rule_expr(mtype, dom);
	push(forwards, {
		idx: length(forwards) + 1,
		match_type: mtype,
		domain: dom,
		expr: expr,
		target_type: ttype,
		upstream: upstream,
		allow_aaaa: allow_aaaa
	});

	if (allow_aaaa)
		push(allow_aaaa_rules, expr);
	if (allow_private && mtype !== 'keyword')
		push(rebind_domains, dom);
});

// Tab 4 Table A: Whitelist domains
cur.foreach('v6dns_policy', 'whitelist_domain', function(s) {
	if ((s.enabled ?? '1') !== '1')
		return;
	let dom = clean_domain(s.domain);
	if (!dom)
		return;
	let mtype = (s.match_type === 'full') ? 'full' : 'domain';
	let expr = rule_expr(mtype, dom);
	push(allow_aaaa_rules, expr);
	if (s.force_ipv6 === '1')
		push(force_ipv6_rules, expr);
});

// Tab 4 Table B: Static IPv6 CIDRs
cur.foreach('v6dns_policy', 'whitelist_ip6', function(s) {
	if ((s.enabled ?? '1') !== '1')
		return;
	let cidr = trim(s.cidr || '');
	if (!is_ipv6_cidr(cidr))
		return;
	push(static_ip6_entries, cidr);
});

let rules_runtime_dir = '/var/etc/v6dns-policy/rules';

// Write helper rule files
writefile(`${stage_dir}/rules/ipv6_allowed_domains.txt`,
	length(allow_aaaa_rules) ? join('\n', uniq(allow_aaaa_rules)) + '\n' : '');
writefile(`${stage_dir}/rules/force_ipv6_domains.txt`,
	length(force_ipv6_rules) ? join('\n', uniq(force_ipv6_rules)) + '\n' : '');
writefile(`${stage_dir}/rules/ntp_domains.txt`,
	join('\n', [
		'domain:ntp.aliyun.com',
		'domain:ntp.tencent.com',
		'domain:time.pool.aliyun.com',
		'domain:cn.pool.ntp.org',
		'domain:ntp.ntsc.ac.cn'
	]) + '\n');

for (let ov in overrides) {
	writefile(`${stage_dir}/rules/ov_${ov.idx}.txt`, `${ov.expr}\n`);
}
for (let fw in forwards) {
	writefile(`${stage_dir}/rules/fwd_${fw.idx}.txt`, `${fw.expr}\n`);
}

// Write sidecar lists for shell applier (nftables + dnsmasq)
writefile(`${stage_dir}/static_ip6.list`,
	length(static_ip6_entries) ? join('\n', uniq(static_ip6_entries)) + '\n' : '');
writefile(`${stage_dir}/rebind_domains.list`,
	length(rebind_domains) ? join('\n', uniq(rebind_domains)) + '\n' : '');

// Build MosDNS v5 YAML
let y = [];
push(y, 'log:');
push(y, '  level: error');
push(y, '  file: "/tmp/mosdns-v6dns.log"');
push(y, '');
push(y, 'api:');
push(y, '  http: "127.0.0.1:9091"');
push(y, '');
push(y, 'plugins:');

// Domain / IP sets
push(y, '  - tag: ntp_domains');
push(y, '    type: domain_set');
push(y, '    args:');
push(y, '      files:');
push(y, `        - ${yaml_str(rules_runtime_dir + '/ntp_domains.txt')}`);
push(y, '');

push(y, '  - tag: ipv6_allowed_domains');
push(y, '    type: domain_set');
push(y, '    args:');
push(y, '      files:');
push(y, `        - ${yaml_str(rules_runtime_dir + '/ipv6_allowed_domains.txt')}`);
push(y, '');

push(y, '  - tag: force_ipv6_domains');
push(y, '    type: domain_set');
push(y, '    args:');
push(y, '      files:');
push(y, `        - ${yaml_str(rules_runtime_dir + '/force_ipv6_domains.txt')}`);
push(y, '');

push(y, '  - tag: geosite_cn');
push(y, '    type: domain_set');
push(y, '    args:');
push(y, '      files:');
push(y, '        - "/var/mosdns/geosite_cn.txt"');
push(y, '');

push(y, '  - tag: geosite_no_cn');
push(y, '    type: domain_set');
push(y, '    args:');
push(y, '      files:');
push(y, '        - "/var/mosdns/geosite_geolocation-!cn.txt"');
push(y, '');

push(y, '  - tag: geoip_cn');
push(y, '    type: ip_set');
push(y, '    args:');
push(y, '      files:');
push(y, '        - "/var/mosdns/geoip_cn.txt"');
push(y, '');

for (let ov in overrides) {
	push(y, `  - tag: ov_dom_${ov.idx}`);
	push(y, '    type: domain_set');
	push(y, '    args:');
	push(y, '      files:');
	push(y, `        - ${yaml_str(rules_runtime_dir + '/ov_' + ov.idx + '.txt')}`);
	push(y, '');
}

for (let fw in forwards) {
	push(y, `  - tag: fwd_dom_${fw.idx}`);
	push(y, '    type: domain_set');
	push(y, '    args:');
	push(y, '      files:');
	push(y, `        - ${yaml_str(rules_runtime_dir + '/fwd_' + fw.idx + '.txt')}`);
	push(y, '');

	if (fw.target_type === 'custom') {
		let addr = fw.upstream;
		if (!match(addr, /^(udp|tcp|tls|https|quic):\/\//))
			addr = `udp://${addr}`;
		push(y, `  - tag: fwd_up_${fw.idx}`);
		push(y, '    type: forward');
		push(y, '    args:');
		push(y, '      upstreams:');
		push(y, `        - addr: ${yaml_str(addr)}`);
		push(y, '');
	}
}

// Cache plugin (stored strictly in /tmp, never flash)
push(y, '  - tag: lazy_cache');
push(y, '    type: cache');
push(y, '    args:');
push(y, `      size: ${cache_size}`);
push(y, `      lazy_cache_ttl: ${lazy_ttl}`);
push(y, '      dump_file: "/tmp/mosdns_cache.dump"');
push(y, '      dump_interval: 600');
push(y, '');

// Cold-boot safe domestic UDP (for NTP domains before clock sync)
push(y, '  - tag: upstream_domestic_udp');
push(y, '    type: forward');
push(y, '    args:');
push(y, '      concurrent: 2');
push(y, '      upstreams:');
// Prefer provider resolvers once available. Never forward back to loopback.
let resolvers = [];
for (let line in split(readfile('/tmp/resolv.conf.d/resolv.conf.auto') || '', '\n')) {
	let m = match(line, /^nameserver\s+([0-9.]+)\s*$/);
	if (m && is_ipv4(m[1]) && !match(m[1], /^(127\.|0\.)/) && index(resolvers, m[1]) < 0)
		push(resolvers, m[1]);
}
if (!length(resolvers))
	resolvers = [ '223.5.5.5', '119.29.29.29' ];
for (let addr in slice(resolvers, 0, 3))
	push(y, '        - addr: "udp://' + addr + ':53"');
push(y, '');

// Domestic encrypted DoH with explicit dial_addr IPs (zero bootstrap deadlock)
push(y, '  - tag: upstream_domestic_doh');
push(y, '    type: forward');
push(y, '    args:');
push(y, '      concurrent: 2');
push(y, '      upstreams:');
push(y, '        - addr: "https://223.5.5.5/dns-query"');
push(y, '          dial_addr: "223.5.5.5:443"');
push(y, '          idle_timeout: 30');
push(y, '        - addr: "https://1.12.12.12/dns-query"');
push(y, '          dial_addr: "1.12.12.12:443"');
push(y, '          idle_timeout: 30');
push(y, '');

// Overseas encrypted DoH strictly via PassWall SOCKS5 when active
if (passwall_active) {
	push(y, '  - tag: upstream_overseas_proxy');
	push(y, '    type: forward');
	push(y, '    args:');
	push(y, '      concurrent: 2');
	push(y, `      socks5: ${yaml_str('127.0.0.1:' + passwall_port)}`);
	push(y, '      upstreams:');
	push(y, '        - addr: "https://1.1.1.1/dns-query"');
	push(y, '          dial_addr: "1.1.1.1:443"');
	push(y, '          idle_timeout: 30');
	push(y, '        - addr: "https://8.8.8.8/dns-query"');
	push(y, '          dial_addr: "8.8.8.8:443"');
	push(y, '          idle_timeout: 30');
	push(y, '');
}

// Reusable overseas query sequence (use the direct resolver until SOCKS is ready)
push(y, '  - tag: query_overseas');
push(y, '    type: sequence');
push(y, '    args:');
if (passwall_active) {
	push(y, '      - exec: $upstream_overseas_proxy');
} else {
	push(y, '      - exec: $upstream_domestic_udp');
}
push(y, '');

// Reusable nftset /128 writer for approved AAAA responses
push(y, '  - tag: record_ipv6_allow_dyn');
push(y, '    type: sequence');
push(y, '    args:');
push(y, '      - matches:');
push(y, '          - has_resp');
push(y, '          - qtype 28');
push(y, '        exec: nftset inet,fw4,ipv6_allow_dyn,ipv6_addr,128');
push(y, '');

// Main pipeline sequence
push(y, '  - tag: main_sequence');
push(y, '    type: sequence');
push(y, '    args:');

// Step 1: Forced static DNS overrides (qtype isolated)
for (let ov in overrides) {
	let target_qtype = (ov.record_type === 'AAAA') ? '28' : '1';
	let other_qtype = (ov.record_type === 'AAAA') ? '1' : '28';
	push(y, '      - matches:');
	push(y, `          - qname $ov_dom_${ov.idx}`);
	push(y, `          - qtype ${target_qtype}`);
	push(y, `        exec: black_hole ${ov.target_ip}`);
	push(y, '      - matches:');
	push(y, `          - qname $ov_dom_${ov.idx}`);
	push(y, `          - qtype ${target_qtype}`);
	push(y, '          - has_resp');
	push(y, '        exec: accept');
	if (ov.block_other) {
		push(y, '      - matches:');
		push(y, `          - qname $ov_dom_${ov.idx}`);
		push(y, `          - qtype ${other_qtype}`);
		push(y, '        exec: reject 0');
	}
}

// Step 2: Block HTTPS/SVCB (qtype 65) for non-whitelisted domains to prevent ipv6hint bypass
push(y, '      - matches:');
push(y, '          - qtype 65');
push(y, '          - "!qname $ipv6_allowed_domains"');
push(y, '        exec: reject 0');

// Step 3: Block AAAA (qtype 28) for non-whitelisted domains BEFORE cache & upstream
push(y, '      - matches:');
push(y, '          - qtype 28');
push(y, '          - "!qname $ipv6_allowed_domains"');
push(y, '        exec: reject 0');

// Step 4: Force IPv6 (reject A with RCODE 0) for whitelist domains with force_ipv6=1
push(y, '      - matches:');
push(y, '          - qtype 1');
push(y, '          - qname $force_ipv6_domains');
push(y, '        exec: reject 0');

// Step 5: Cold-boot safe NTP direct resolution
push(y, '      - matches: qname $ntp_domains');
push(y, '        exec: $upstream_domestic_udp');
push(y, '      - matches:');
push(y, '          - qname $ntp_domains');
push(y, '          - has_resp');
push(y, '        exec: $record_ipv6_allow_dyn');
push(y, '      - matches:');
push(y, '          - qname $ntp_domains');
push(y, '          - has_resp');
push(y, '        exec: accept');

// Step 6: Custom DNS forward rules (Tab 3)
for (let fw in forwards) {
	let target_exec = passwall_active ? '$upstream_domestic_doh' : '$upstream_domestic_udp';
	if (fw.target_type === 'custom')
		target_exec = `$fwd_up_${fw.idx}`;
	else if (fw.target_type === 'passwall_proxy')
		target_exec = '$query_overseas';

	push(y, '      - matches:');
	push(y, `          - qname $fwd_dom_${fw.idx}`);
	push(y, `        exec: ${target_exec}`);
	push(y, '      - matches:');
	push(y, `          - qname $fwd_dom_${fw.idx}`);
	push(y, '          - has_resp');
	push(y, '        exec: $record_ipv6_allow_dyn');
	push(y, '      - matches:');
	push(y, `          - qname $fwd_dom_${fw.idx}`);
	push(y, '          - has_resp');
	push(y, '        exec: accept');
}

// Step 7: Optimistic cache + ALWAYS sync cached AAAA into @ipv6_allow_dyn (/128)
push(y, '      - exec: $lazy_cache');
push(y, '      - matches: has_resp');
push(y, '        exec: $record_ipv6_allow_dyn');
push(y, '      - matches: has_resp');
push(y, '        exec: accept');

// Without a live proxy, all ordinary queries use the same direct resolver.
// Keep the policy checks, local overrides and per-domain forwards above.
if (!passwall_active) {
	push(y, '      - exec: $upstream_domestic_udp');
	push(y, '      - exec: $record_ipv6_allow_dyn');
} else {
push(y, '      - matches: qname $geosite_cn');
push(y, '        exec: $upstream_domestic_doh');
push(y, '      - matches:');
push(y, '          - qname $geosite_cn');
push(y, '          - has_resp');
push(y, '        exec: $record_ipv6_allow_dyn');
push(y, '      - matches:');
push(y, '          - qname $geosite_cn');
push(y, '          - has_resp');
push(y, '        exec: accept');

push(y, '      - matches: qname $geosite_no_cn');
push(y, '        exec: $query_overseas');
push(y, '      - matches:');
push(y, '          - qname $geosite_no_cn');
push(y, '          - has_resp');
push(y, '        exec: $record_ipv6_allow_dyn');
push(y, '      - matches:');
push(y, '          - qname $geosite_no_cn');
push(y, '          - has_resp');
push(y, '        exec: accept');

// Fallback for unclassified domains: domestic only if resp_ip is CN, else overseas
push(y, '      - exec: $upstream_domestic_doh');
push(y, '      - matches:');
push(y, '          - has_resp');
push(y, '          - resp_ip $geoip_cn');
push(y, '        exec: $record_ipv6_allow_dyn');
push(y, '      - matches:');
push(y, '          - has_resp');
push(y, '          - resp_ip $geoip_cn');
push(y, '        exec: accept');
push(y, '      - exec: $query_overseas');
push(y, '      - exec: $record_ipv6_allow_dyn');
push(y, '');

}

// Local UDP + TCP listeners on 127.0.0.1:5335
push(y, '  - tag: udp_server');
push(y, '    type: udp_server');
push(y, '    args:');
push(y, '      entry: main_sequence');
push(y, `      listen: ${yaml_str('127.0.0.1:' + mosdns_port)}`);
push(y, '');
push(y, '  - tag: tcp_server');
push(y, '    type: tcp_server');
push(y, '    args:');
push(y, '      entry: main_sequence');
push(y, `      listen: ${yaml_str('127.0.0.1:' + mosdns_port)}`);
push(y, '');

writefile(`${stage_dir}/mosdns-v6dns.yaml`, join('\n', y));
print('OK\n');
