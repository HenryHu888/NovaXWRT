#!/usr/bin/ucode
'use strict';

import { writefile, mkdir } from 'fs';
import { cursor } from 'uci';

let stage_dir = ARGV[0] || '/tmp/v6dns-policy.stage';
let proxy_required = (ARGV[1] === '1');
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

let cur = cursor();
cur.load('v6dns_policy');

let mosdns_port = cur.get('v6dns_policy', 'global', 'mosdns_port') || '5335';
// :5335 is the unclassified system entry. Only loopback ChinaDNS uses
// the tagged entries. An invalid port must not alias those listeners.
if (!match(mosdns_port, /^[1-9][0-9]{0,4}$/) || int(mosdns_port) > 65535 ||
    int(mosdns_port) == 5336 || int(mosdns_port) == 5337)
	die('Invalid managed DNS port');
if (proxy_required && (!match(passwall_port, /^[1-9][0-9]{0,4}$/) || int(passwall_port) > 65535))
	die('Invalid SOCKS port');

let cache_size = int(cur.get('v6dns_policy', 'global', 'cache_size') || '16384');
if (cache_size < 1024)
	cache_size = 16384;

let lazy_ttl = int(cur.get('v6dns_policy', 'global', 'lazy_cache_ttl') || '86400');
if (lazy_ttl < 60)
	lazy_ttl = 86400;

mkdir(stage_dir, 0755);
mkdir(`${stage_dir}/rules`, 0755);

// Only literal node hostnames can bootstrap the proxy. No suffix match,
// subscription URL, SNI or transparent fallback for ordinary clients.
let endpoints = [];
let chn_direct = false, use_gfw = false;
if (proxy_required) {
	cur.load('passwall');
	chn_direct = (cur.get('passwall', '@global[0]', 'chn_list') || 'direct') === 'direct';
	use_gfw = cur.get('passwall', '@global[0]', 'use_gfw_list') !== '0';
	cur.foreach('passwall', 'nodes', function(node) {
		let host = replace(lc(trim(node.address || '')), /[.]$/, '');
		if (host && !is_ipv4(host) && length(host) <= 253 &&
		    match(host, /^[a-z0-9_-]+([.][a-z0-9_-]+)+$/))
			push(endpoints, 'full:' + host);
	});
}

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
writefile(stage_dir + '/rules/proxy_endpoints.txt',
	length(endpoints) ? join('\n', uniq(endpoints)) + '\n' : '');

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

// The standalone entry stays usable while PassWall is (re)starting.
// Both daemons read the same validated snapshot, never a changing download.
if (chn_direct) {
	for (let name in (use_gfw ? ['chnlist', 'gfwlist'] : ['chnlist'])) {
		push(y, `  - tag: ${name}`);
		push(y, '    type: domain_set');
		push(y, '    args:');
		push(y, `      files: [${yaml_str(rules_runtime_dir + '/' + name)}]`);
	}
}

// Domain / IP sets
push(y, '  - tag: proxy_endpoints');
push(y, '    type: domain_set');
push(y, '    args:');
push(y, '      files:');
push(y, `        - ${yaml_str(rules_runtime_dir + '/proxy_endpoints.txt')}`);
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

// One cache instance per route. Each captures its own continuation for
// single-flight misses, lazy updates and hot-name prefetch. No disk restore.
function cache(name, size) {
	push(y, `  - tag: ${name}`);
	push(y, '    type: cache');
	push(y, '    args:');
	push(y, `      size: ${size}`);
	push(y, `      lazy_cache_ttl: ${lazy_ttl}`);
	push(y, '      coalesce_misses: true');
	push(y, '      prefetch: true');
	push(y, '      prefetch_min_hits: 8');
	push(y, '      prefetch_before_expire: 10');
	push(y, '      prefetch_scan_interval: 10');
	push(y, '');
}
let proxy_size = proxy_required ? int(cache_size / 2) : 0;
cache('domestic_cache', cache_size - proxy_size);
if (proxy_required)
	cache('proxy_cache', proxy_size);

// Domestic encrypted DoH with explicit dial_addr IPs (zero bootstrap deadlock)
push(y, '  - tag: upstream_domestic_doh');
push(y, '    type: forward');
push(y, '    args:');
push(y, '      concurrent: 2');
push(y, '      upstreams:');
push(y, '        - addr: "https://223.5.5.5/dns-query"');
push(y, '          dial_addr: "223.5.5.5:443"');
push(y, '          idle_timeout: 90');
push(y, '          share_doh: true');
push(y, '        - addr: "https://1.12.12.12/dns-query"');
push(y, '          dial_addr: "1.12.12.12:443"');
push(y, '          idle_timeout: 90');
push(y, '          share_doh: true');
push(y, '');

// Overseas encrypted DoH strictly via PassWall SOCKS5 when active
if (proxy_required) {
	push(y, '  - tag: upstream_overseas_proxy');
	push(y, '    type: forward');
	push(y, '    args:');
	push(y, '      concurrent: 2');
	push(y, `      socks5: ${yaml_str('127.0.0.1:' + passwall_port)}`);
	push(y, '      upstreams:');
	push(y, '        - addr: "https://1.1.1.1/dns-query"');
	push(y, '          dial_addr: "1.1.1.1:443"');
	push(y, '          idle_timeout: 90');
	push(y, '          share_doh: true');
	push(y, '        - addr: "https://8.8.8.8/dns-query"');
	push(y, '          dial_addr: "8.8.8.8:443"');
	push(y, '          idle_timeout: 90');
	push(y, '          share_doh: true');
	push(y, '');
}

// Reusable nftset /128 writer for approved AAAA responses
push(y, '  - tag: record_ipv6_allow_dyn');
push(y, '    type: sequence');
push(y, '    args:');
push(y, '      - matches:');
push(y, '          - has_resp');
push(y, '          - qtype 28');
push(y, '        exec: nftset inet,fw4,ipv6_allow_dyn,ipv6_addr,128');
push(y, '');

function sequence(name) {
	push(y, `  - tag: ${name}`);
	push(y, '    type: sequence');
	push(y, '    args:');
}

// A terminal goto selects the entire continuation before any cache access.
// Failure, NODATA and CNAME answers cannot fall through to the other route.
function route(name, upstream) {
	sequence(name + '_route');
	push(y, `      - exec: $${name}_cache`);
	push(y, '      - matches: "!has_resp"');
	push(y, `        exec: $${upstream}`);
	push(y, '      - exec: $record_ipv6_allow_dyn');
	push(y, '');
}
route('domestic', 'upstream_domestic_doh');
if (proxy_required)
	route('proxy', 'upstream_overseas_proxy');

sequence('policy');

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

// Step 2: Block SVCB and HTTPS (qtypes 64 and 65) for non-whitelisted domains to prevent ipv6hint bypass
push(y, '      - matches:');
push(y, '          - qtype 64 65');
push(y, '          - "!qname $ipv6_allowed_domains"');
push(y, '        exec: reject 0');

// Step 3: Block AAAA (qtype 28) for non-whitelisted domains BEFORE cache & upstream
push(y, '      - matches:');
push(y, '          - qtype 28');
push(y, '          - "!qname $ipv6_allowed_domains"');
push(y, '        exec: reject 0');

// Step 4: Force IPv6. Suppress A and HTTPS/SVCB ipv4hint as well.
push(y, '      - matches:');
push(y, '          - qtype 1 64 65');
push(y, '          - qname $force_ipv6_domains');
push(y, '        exec: reject 0');

// Step 5: Explicit DNS forwarding rules precede the default route.
for (let fw in forwards) {
	let target_exec = '$upstream_domestic_doh';
	if (fw.target_type === 'custom')
		target_exec = `$fwd_up_${fw.idx}`;
	else if (fw.target_type === 'passwall_proxy')
		target_exec = proxy_required ? '$upstream_overseas_proxy' : 'reject 2';

	push(y, '      - matches:');
	push(y, `          - qname $fwd_dom_${fw.idx}`);
	push(y, `        exec: ${target_exec}`);
	push(y, '      - matches:');
	push(y, `          - qname $fwd_dom_${fw.idx}`);
	push(y, '          - has_resp');
	push(y, '        exec: $record_ipv6_allow_dyn');
	push(y, '      - matches:');
	push(y, `          - qname $fwd_dom_${fw.idx}`);
	push(y, '        exec: accept');
}

// Exact A/AAAA bootstrap only. Never inherit a suffix exception from a
// node address, SNI, download address or subscription URL.
if (proxy_required) {
	push(y, '      - matches:');
	push(y, '          - qname $proxy_endpoints');
	push(y, '          - qtype 1 28');
	push(y, '        exec: goto domestic_route');
}
push(y, '');

function listener(name, port, target) {
	sequence(name);
	push(y, '      - exec: jump policy');
	if (name === 'main_sequence' && chn_direct) {
		if (use_gfw) {
			push(y, '      - matches: qname $gfwlist');
			push(y, '        exec: goto proxy_route');
		}
		push(y, '      - matches: qname $chnlist');
		push(y, '        exec: goto domestic_route');
	}
	push(y, `      - exec: goto ${target}_route`);
	for (let proto in ['udp', 'tcp']) {
		push(y, `  - tag: ${name}_${proto}`);
		push(y, `    type: ${proto}_server`);
		push(y, '    args:');
		push(y, `      entry: ${name}`);
		push(y, `      listen: ${yaml_str('127.0.0.1:' + port)}`);
	}
}
listener('main_sequence', mosdns_port, proxy_required ? 'proxy' : 'domestic');
if (proxy_required) {
	listener('china_sequence', '5336', 'domestic');
	listener('trust_sequence', '5337', 'proxy');
}

let config = join('\n', y) + '\n';
assert(writefile(`${stage_dir}/mosdns-v6dns.yaml`, config) == length(config));
print('OK\n');
