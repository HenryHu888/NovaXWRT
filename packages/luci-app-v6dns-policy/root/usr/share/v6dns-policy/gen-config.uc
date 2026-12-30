#!/usr/bin/ucode
'use strict';

import { access, readfile, writefile, mkdir } from 'fs';
import { cursor } from 'uci';

let stage_dir = ARGV[0] || '/tmp/v6dns-policy.stage';
let proxy_required = (ARGV[1] === '1');
let passwall_port = ARGV[2] || '1070';

function save(path, data) {
	assert(writefile(`${stage_dir}/${path}`, data) === length(data), 'Cannot write DNS policy');
}

function yaml_str(s) {
	return sprintf('%J', s);
}

function clean_domain(d) {
	let v = replace(lc(trim(d || '')), /^\.+|\.+$/g, '');
	if (!length(v) || length(v) > 253 || !match(v, /^[a-z0-9_-]{1,63}(\.[a-z0-9_-]{1,63})*$/))
		die('Invalid domain rule');
	return v;
}

function ip_size(ip) {
	let bytes = iptoarr(ip);
	return bytes ? length(bytes) : 0;
}

function valid_port(v) {
	return !!match(v, /^[1-9][0-9]{0,4}$/) && int(v) <= 65535;
}

// Pin the socket to a literal address. The URL still supplies the TLS identity.
function doh_target(url, dial) {
	let parts = match(url, /^https:\/\/([a-zA-Z0-9.-]+|\[[a-fA-F0-9:]+\])(:([0-9]+))?(\/[a-zA-Z0-9_~.%\/+-]+)$/);
	if (!parts || (parts[3] && !valid_port(parts[3])) ||
	    index(replace(parts[4], /%[a-fA-F0-9]{2}/g, ''), '%') >= 0)
		die('Expected an HTTPS DNS URL');
	let host = lc(replace(parts[1], /^\[|\]$/g, ''));
	let ip = ip_size(host) ? host : trim(dial || '');
	if (!ip_size(ip) || (!ip_size(host) && (!match(host, /[a-z]/) || host != clean_domain(host) ||
	    match(host, /(^|\.)-|-(\.|$)/))))
		die('Expected a numeric DoH dial address');
	return (ip_size(ip) == 16 ? '[' + ip + ']' : ip) + ':' + (parts[3] || '443');
}

function rule_expr(match_type, domain) {
	if (match_type === 'full')
		return `full:${domain}`;
	if (match_type === 'keyword')
		return `keyword:${domain}`;
	return `domain:${domain}`;
}

let cur = cursor();
assert(cur.load('v6dns_policy'), 'Missing DNS policy');

let mosdns_port = cur.get('v6dns_policy', 'global', 'mosdns_port') || '5335';
let reserved = [53, 5336, 5337, 9091, 15064, 15353];
if (!valid_port(mosdns_port) || int(mosdns_port) in reserved)
	die('Invalid managed DNS port');
if (proxy_required && (!valid_port(passwall_port) || int(passwall_port) in reserved || passwall_port == mosdns_port))
	die('Invalid SOCKS port');

function setting(name, fallback, low, high) {
	let n = cur.get('v6dns_policy', 'global', name);
	if (n == null)
		return fallback;
	if (!match(n, /^[0-9]{1,7}$/) || int(n) < low || int(n) > high)
		die('Invalid ' + name);
	return int(n);
}

let cache_size = setting('cache_size', 16384, 1024, 262144);
let lazy_ttl = setting('lazy_cache_ttl', 86400, 0, 86400);

// Only the two built-in DoH pairs participate. Custom routes retain their
// own resolver identity and original transport settings.
let profile = cur.get('v6dns_policy', 'global', 'doh_profile') || 'isp_first';
if (!(profile in ['standard', 'keepalive', 'fixed', 'adaptive', 'fixed_alt', 'adaptive_alt', 'adaptive_hot', 'isp_first']))
	die('Invalid doh_profile');
let fixed_backup = profile in ['fixed', 'fixed_alt', 'isp_first'];
let alternate_ip = profile in ['fixed_alt', 'adaptive_alt'];
let proxy_delay = fixed_backup ? 60 : (profile in ['adaptive', 'adaptive_alt', 'adaptive_hot'] ? 45 : 20);

mkdir(stage_dir, 0755);
mkdir(`${stage_dir}/rules`, 0755);

// Only literal node hostnames can bootstrap the proxy. No suffix match,
// subscription URL, SNI or transparent fallback for ordinary clients.
let endpoints = [];
let chn_direct = false, use_gfw = false;
if (proxy_required) {
	assert(cur.load('passwall'), 'Missing proxy configuration');
	chn_direct = (cur.get('passwall', '@global[0]', 'chn_list') || 'direct') === 'direct';
	use_gfw = cur.get('passwall', '@global[0]', 'use_gfw_list') !== '0';
	cur.foreach('passwall', 'nodes', function(node) {
		let host = replace(lc(trim(node.address || '')), /[.]$/, '');
		if (host && !ip_size(host) && length(host) <= 253 &&
		    match(host, /^[a-z0-9_-]{1,63}([.][a-z0-9_-]{1,63})+$/))
			push(endpoints, 'full:' + host);
	});
}

let overrides = [];
let forwards = [], custom = {};
let allow_aaaa_rules = [];
let allow_hosts = [];
let force_ipv6_rules = [];
let static_ip6_entries = [];
let rebind_domains = [];

// Tab 2: Forced DNS records
cur.foreach('v6dns_policy', 'override', function(s) {
	if ((s.enabled ?? '1') !== '1')
		return;
	let dom = clean_domain(s.domain);
	let rtype = uc(trim(s.record_type || 'AAAA'));
	let ip = trim(s.target_ip || '');
	if (!((rtype === 'AAAA' && ip_size(ip) == 16) || (rtype === 'A' && ip_size(ip) == 4)))
		die('Invalid override address');

	let mtype = (s.match_type === 'domain') ? 'domain' : 'full';
	let block_other = (s.block_other_family === '1');

	push(overrides, {
		expr: rule_expr(mtype, dom),
		record_type: rtype,
		target_ip: ip,
		block_other: block_other
	});
});

// Tab 3: Custom DNS forwards
cur.foreach('v6dns_policy', 'forward', function(s) {
	if ((s.enabled ?? '1') !== '1')
		return;
	let dom = clean_domain(s.domain);
	let mtype = s.match_type || 'domain';
	if (!(mtype in ['domain', 'full', 'keyword']))
		die('Invalid forward match');
	let ttype = s.target_type || 'domestic_doh';
	if (!(ttype in ['domestic_doh', 'passwall_proxy', 'custom']))
		die('Invalid forward target');
	let upstream = trim(s.upstream || '');
	let dial = ttype === 'custom' ? doh_target(upstream, s.dial_ip) : null;

	let allow_private = (s.allow_private === '1');

	let expr = rule_expr(mtype, dom);
	let route = 'goto domestic_route';
	if (ttype === 'custom') {
		let key = upstream + ' ' + dial;
		if (!custom[key])
			custom[key] = { name: 'custom_' + (length(forwards) + 1), upstream, dial };
		route = 'goto ' + custom[key].name + '_route';
	}
	else if (ttype === 'passwall_proxy')
		route = proxy_required ? 'goto proxy_route' : 'reject 2';
	push(forwards, { expr, route });

	if (allow_private && mtype !== 'keyword')
		push(rebind_domains, dom);
});

// Tab 4 Table A: Whitelist domains
cur.foreach('v6dns_policy', 'whitelist_domain', function(s) {
	if ((s.enabled ?? '1') !== '1')
		return;
	let dom = clean_domain(s.domain);
	let mtype = (s.match_type === 'full') ? 'full' : 'domain';
	let expr = rule_expr(mtype, dom);
	push(allow_aaaa_rules, expr);
	push(allow_hosts, dom);
	if (s.force_ipv6 === '1')
		push(force_ipv6_rules, expr);
});

// Tab 4 Table B: Static IPv6 CIDRs
cur.foreach('v6dns_policy', 'whitelist_ip6', function(s) {
	if ((s.enabled ?? '1') !== '1')
		return;
	let cidr = trim(s.cidr || '');
	let parts = split(cidr, '/');
	if (length(parts) > 2 || ip_size(parts[0]) != 16 ||
	    (length(parts) == 2 && !match(parts[1], /^(0|[1-9][0-9]?|1[01][0-9]|12[0-8])$/)))
		die('Invalid IPv6 prefix');
	push(static_ip6_entries, cidr);
});

let rules_runtime_dir = '/var/etc/v6dns-policy/rules';

function list(path, items) {
	save(path, length(items) ? join('\n', uniq(items)) + '\n' : '');
}

list('rules/ipv6_allowed_domains.txt', allow_aaaa_rules);
list('rules/force_ipv6_domains.txt', force_ipv6_rules);
list('rules/proxy_endpoints.txt', endpoints);
list('rebind_domains.list', rebind_domains);

// nft commits a complete batch or leaves the old set intact.
let batch = 'flush set inet xwrt ipv6_allow_static\n';
if (length(static_ip6_entries))
	batch += 'add element inet xwrt ipv6_allow_static { ' + join(', ', uniq(static_ip6_entries)) + ' }\n';
// Apply the LAN DNS switches before either transparent proxy can intercept.
let managed = setting('enabled', 1, 0, 1);
batch += 'flush set inet xwrt hijack_dns\nflush set inet xwrt block_dot\n';
if (managed && setting('hijack_dns53', 1, 0, 1))
	batch += 'add element inet xwrt hijack_dns { 53 }\n';
if (managed && setting('block_dot853', 1, 0, 1))
	batch += 'add element inet xwrt block_dot { 853 }\n';
save('static_ip6.nft', batch);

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
let main_rules = [];
if (chn_direct) {
	// The standalone listener bypasses ChinaDNS. Mirror its plain user
	// suffixes in priority order, without reading its transient caches.
	for (let rule in [
		{ group: 'block', action: 'reject 0' },
		{ group: 'direct', action: 'goto domestic_route' },
		{ group: 'proxy', action: 'goto proxy_route' }
	]) {
		let group = rule.group;
		let path = '/etc/passwall/rules/' + group + '_host';
		if (cur.get('passwall', '@global[0]', 'use_' + group + '_list') !== '1' || !access(path))
			continue;
		let raw = readfile(path);
		assert(raw != null, 'Cannot read ' + path);
		let domains = [];
		for (let line in split(raw, '\n')) {
			if (match(line, /[#:]/))
				continue;
			// As in PassWall get_std_domain(), retain labels after the last wildcard.
			let host = replace(lc(trim(line)), /^\.+|\.+$/g, '');
			host = replace(host, /^.*\*[^.]*\./, '');
			if (length(host) <= 253 && match(host, /^[a-z0-9_-]{1,63}(\.[a-z0-9_-]{1,63})*$/))
				push(domains, 'domain:' + host);
		}
		if (length(domains)) {
			list('rules/user_' + group, domains);
			push(main_rules, { name: 'user_' + group, action: rule.action });
		}
	}
	if (use_gfw)
		push(main_rules, { name: 'gfwlist', action: 'goto proxy_route' });
	push(main_rules, { name: 'chnlist', action: 'goto domestic_route' });
	for (let rule in main_rules) {
		push(y, `  - tag: ${rule.name}`);
		push(y, '    type: domain_set');
		push(y, '    args:');
		push(y, `      files: [${yaml_str(rules_runtime_dir + '/' + rule.name)}]`);
	}
}

for (let name in ['proxy_endpoints', 'ipv6_allowed_domains', 'force_ipv6_domains']) {
	push(y, `  - tag: ${name}`);
	push(y, '    type: domain_set');
	push(y, '    args:');
	push(y, `      files: [${yaml_str(rules_runtime_dir + '/' + name + '.txt')}]`);
}

// K still requires the managed split and both classification lists.
// Without a valid WAN or WAN6 resolver, use domestic DoH.
let use_isp = profile == 'isp_first' && managed && proxy_required && chn_direct && use_gfw;
// Explicit forward rules promise a particular resolver, even for CN names.
// Apply the same exclusion to synthetic cache refreshes.
if (use_isp && length(forwards)) {
	push(y, '  - tag: isp_exclude');
	push(y, '    type: domain_set');
	push(y, '    args:');
	push(y, '      exps:');
	for (let fw in forwards)
		push(y, '        - ' + yaml_str(fw.expr));
}

// Share a transport only when the HTTPS identity and pinned socket agree.
function forward(name, servers, delay, proxy) {
	push(y, `  - tag: ${name}`);
	push(y, '    type: forward');
	push(y, '    args:');
	if (delay) {
		push(y, '      concurrent: 2');
		if (use_isp && name == 'upstream_domestic_doh')
			push(y, '      xwrt_isp: true');
		let timer = proxy && !fixed_backup ? 'hedge_ms' : 'failover_ms';
		push(y, `      ${timer}: ${delay}`);
	}
	if (proxy)
		push(y, `      socks5: ${yaml_str('127.0.0.1:' + passwall_port)}`);
	push(y, '      upstreams:');
	for (let server in servers) {
		push(y, `        - addr: ${yaml_str(server.upstream)}`);
		if (use_isp && delay) {
			let tag = {
				'223.5.5.5:443': 'ali', '1.12.12.12:443': 'tencent',
				'1.1.1.1:443': 'cf', '8.8.8.8:443': 'google'
			}[server.dial];
			assert(tag, 'Unexpected managed resolver');
			push(y, `          tag: ${tag}`);
		}
		push(y, `          dial_addr: ${yaml_str(server.dial)}`);
		// Keep a verified direct fallback on IPv6-only links, including first boot.
		if (profile == 'isp_first' && name == 'upstream_domestic_doh' && server.dial == '223.5.5.5:443')
			push(y, '          dial_fallback6: ["[2400:3200::1]:443", "[2400:3200:baba::1]:443"]');
		push(y, delay && profile != 'standard' ? '          idle_timeout: 300' : '          idle_timeout: 90');
		push(y, '          share_doh: true');
	}
}

function doh(ip, host) {
	return { upstream: 'https://' + (host || ip) + '/dns-query', dial: ip + ':443' };
}

function cache(name, size, ttl) {
	push(y, `  - tag: ${name}_cache`);
	push(y, '    type: cache');
	push(y, '    args:');
	push(y, `      size: ${size}`);
	push(y, `      lazy_cache_ttl: ${ttl}`);
	push(y, '      coalesce_misses: true');
	push(y, '      prefetch: true');
	// Keep r24's 25% remaining-TTL guard, single-flight and retry budget.
	let hot = profile == 'adaptive_hot' && name in ['domestic', 'proxy'];
	push(y, hot ? '      prefetch_min_hits: 3' : '      prefetch_min_hits: 8');
	push(y, hot ? '      prefetch_before_expire: 30' : '      prefetch_before_expire: 10');
	push(y, '      prefetch_on_hit: true');
}

// Reserve at most one eighth for explicit destinations in 64-entry blocks.
let custom_size = length(custom) ? 64 * int(cache_size / (512 * length(custom))) : 0;
if (custom_size > 2048)
	custom_size = 2048;
for (let k in custom) {
	let fw = custom[k];
	forward(fw.name + '_doh', [fw], 0, false);
	if (custom_size)
		cache(fw.name, custom_size, 0);
}
let shared = cache_size - custom_size * length(custom);
let proxy_size = proxy_required ? int(shared / 2) : 0;
cache('domestic', shared - proxy_size, lazy_ttl);
forward('upstream_domestic_doh', [doh(alternate_ip ? '223.6.6.6' : '223.5.5.5', 'dns.alidns.com'), doh('1.12.12.12')], 150, false);
if (proxy_required) {
	cache('proxy', proxy_size, lazy_ttl);
	forward('upstream_overseas_proxy', [doh('1.1.1.1'), doh('8.8.8.8')], proxy_delay, true);
}

// Wrap each listener once. The same continuation serves real and synthetic
// lookups, including overrides, per-route caches and terminal failures.
push(y, '  - tag: ipv6_policy');
push(y, '    type: xwrt_ipv6');
push(y, '    args:');
push(y, '      allowed: ipv6_allowed_domains');
push(y, '      forced: force_ipv6_domains');
// Only the literal names entered by the administrator can be looked up.
// Descendants of suffix rules still require an observed answer.
if (managed && length(allow_hosts))
	push(y, '      hosts: ' + yaml_str(uniq(allow_hosts)));
push(y, '');

function sequence(name) {
	push(y, `  - tag: ${name}`);
	push(y, '    type: sequence');
	push(y, '    args:');
}

// A terminal goto selects the entire continuation before any cache access.
// Failure, NODATA and CNAME answers cannot fall through to the other route.
function route(name, upstream, cached) {
	sequence(name + '_route');
	if (cached)
		push(y, `      - exec: $${name}_cache`);
	push(y, '      - matches: "!has_resp"');
	push(y, `        exec: $${upstream}`);
}
route('domestic', 'upstream_domestic_doh', true);
if (proxy_required)
	route('proxy', 'upstream_overseas_proxy', true);
for (let k in custom)
	route(custom[k].name, custom[k].name + '_doh', custom_size > 0);

sequence('policy');

// Overrides may narrow an allowed answer, never grant IPv6. An override
// excluded by the whitelist must not suppress the permitted family either.
for (let ov in overrides) {
	let target_qtype = (ov.record_type === 'AAAA') ? '28' : '1';
	let other_qtype = (ov.record_type === 'AAAA') ? '1' : '28';
	push(y, '      - matches:');
	push(y, `          - qname ${ov.expr}`);
	push(y, `          - qtype ${target_qtype}`);
	push(y, `        exec: black_hole ${ov.target_ip}`);
	push(y, '      - matches:');
	push(y, `          - qname ${ov.expr}`);
	push(y, `          - qtype ${target_qtype}`);
	push(y, '          - has_resp');
	push(y, '        exec: accept');
	if (ov.block_other) {
		// The resolver only stamps 6006 for unlisted dual-stack requests.
		// Keep the whitelisted and restricted paths compatible with R6.
		if (ov.record_type === 'AAAA') {
			push(y, '      - matches:');
			push(y, `          - qname ${ov.expr}`);
			push(y, '          - mark 6006');
			push(y, '          - qtype 1 64 65');
			push(y, '        exec: reject 0');
		}
		push(y, '      - matches:');
		push(y, `          - qname ${ov.expr}`);
		push(y, ov.record_type === 'AAAA'
			? '          - qname $ipv6_allowed_domains'
			: '          - "!qname $force_ipv6_domains"');
		push(y, `          - qtype ${other_qtype} 64 65`);
		push(y, '        exec: reject 0');
	}
}

// Explicit rules are terminal, including a failed proxy or custom upstream.
for (let fw in forwards) {
	push(y, `      - matches: qname ${fw.expr}`);
	push(y, `        exec: ${fw.route}`);
}

// Exact A/AAAA bootstrap only. Never inherit a suffix exception from a
// node address, SNI, download address or subscription URL.
if (proxy_required) {
	push(y, '      - matches:');
	push(y, '          - qname $proxy_endpoints');
	push(y, '          - qtype 1 28');
	push(y, '        exec: goto domestic_route');
}
if (!length(overrides) && !length(forwards) && !proxy_required)
	push(y, '      - exec: return');
push(y, '');

function listener(name, port, target) {
	sequence(name);
	push(y, `      - exec: $ipv6_policy ${name}`);
	push(y, '      - exec: jump policy');
	if (name === 'main_sequence') {
		for (let rule in main_rules) {
			push(y, '      - matches: qname $' + rule.name);
			push(y, '        exec: ' + rule.action);
		}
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
save('mosdns-v6dns.yaml', config);
print('OK\n');
