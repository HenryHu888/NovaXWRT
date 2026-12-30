// Run with the locked ucode or offline WASM. See docs/novax-devices.md.
'use strict';
import { inventory, parse_mld, mac } from 'novax.inventory';
import { describe, plan, rule, inspect, section, stage } from 'novax.policy';

let a = '02:00:00:00:01:01', b = '02:00:00:00:01:02', c1 = '02:00:00:00:01:03';
let mld = '02:00:00:00:10:01', l2 = '02:00:00:00:10:02', l5 = '02:00:00:00:10:05';
let dev = 'br-lan';
let dump = "connected sta MLD dump start================>\nconnected ap mld index=1\n" +
	"Connected sta mld macBSSID 02:00:00:00:10:01\n" +
	"affiliated sta[0] mac 02:00:00:00:10:02\naffiliated sta[0] BSSID 02:00:00:00:20:02\n" +
	"affiliated sta[0] Link ID 0\naffiliated sta[0] bytes send=1500\naffiliated sta[0] bytes received=780\n" +
	"affiliated sta[0] signal strength=-58\n" +
	"affiliated sta[1] mac 02:00:00:00:10:05\naffiliated sta[1] BSSID 02:00:00:00:20:05\n" +
	"affiliated sta[1] Link ID 1\naffiliated sta[1] bytes send=290500\naffiliated sta[1] bytes received=5404\n" +
	"affiliated sta[1] signal strength=-48\nConnectd STA MLD dump end<================\n";
let s = {
	lan: dev, now: 1800000000, mld: dump,
	nets: {
		'br-lan': { name: 'lan', ranges: [ { address: '192.0.2.1', mask: 24 } ] },
		'br-lan.20': { name: 'iot', ranges: [ { address: '198.51.100.1', mask: 24 } ] }
	},
	aps: [
		{ dev, ifname: 'ra0', band: '2g', channel: 6, bssid: '02:00:00:00:20:02', mode: 'EHT20',
			stations: [ { mac: l2, authorized: true, signal: -57, tx: { rate: 172000 }, rx: { rate: 86000 } } ] },
		{ dev, ifname: 'rax0', band: '5g', channel: 36, bssid: '02:00:00:00:20:05', mode: 'EHT160',
			stations: [ { mac: l5, authorized: true, signal: -48, tx: { rate: 2304000 }, rx: { rate: 1728000 } } ] }
	],
	fdb: [
		{ mac: a, ifname: 'lan1', master: dev, updated: 3, state: '' },
		{ mac: mld, ifname: 'ra0', master: dev, updated: 2, state: '' },
		{ mac: '02:00:00:00:01:04', ifname: 'lan2', master: dev, updated: 1, state: '' },
		{ mac: '02:00:00:00:01:99', ifname: 'lan2', master: dev, state: 'permanent' },
		{ mac: '33:33:00:00:00:01', ifname: 'lan2', master: dev, updated: 0 },
		{ mac: '02:00:00:00:02:06', vlan: 20, ifname: 'lan3', master: dev, updated: 21 }
	],
	neigh: [
		{ dev, lladdr: a, dst: '192.0.2.17', state: [ 'REACHABLE' ], confirmed: 5 },
		{ dev, lladdr: a, dst: '2001:db8:0:1::17', state: [ 'REACHABLE' ], confirmed: 6 },
		{ dev, lladdr: mld, dst: '192.0.2.28', state: [ 'REACHABLE' ], confirmed: 2 },
		{ dev, lladdr: mld, dst: '2001:db8:0:1::28', state: [ 'REACHABLE' ], confirmed: 8 },
		{ dev, lladdr: mld, dst: '2001:db8:0:1:789a:1234:5678:9abc', state: [ 'REACHABLE' ], confirmed: 5 },
		{ dev, lladdr: mld, dst: 'fe80::28', state: [ 'STALE' ], confirmed: 73 },
		{ dev, lladdr: '02:00:00:00:01:07', dst: '192.0.2.71', state: [ 'STALE' ], confirmed: 360 },
		{ dev: 'eth1', lladdr: '02:00:00:00:01:08', dst: '203.0.113.1', state: [ 'REACHABLE' ] }
	],
	leases: [
		'1800001200 ' + mld + ' 192.0.2.28 Audio *',
		'1799999800 ' + b + ' 192.0.2.17 Audio *',
		'1800001200 ' + c1 + ' 192.0.2.33 Audio *'
	],
	hosts: [ { mac: [ c1 ], ip: '192.0.2.33', name: 'Audio' } ],
	dhcp6: { 'br-lan': { leases: [
		{ duid: '00030001020000001001', iaid: 42, flags: [ 'bound' ], valid: 3200,
			'ipv6-addr': [ { address: '2001:db8:0:1::28', 'valid-lifetime': 1200 } ] },
		{ duid: '00030001020000001001', iaid: 43, flags: [ 'bound' ], valid: 1200,
			'ipv6-addr': [ { address: '2001:db8:0:1::44', 'valid-lifetime': 1200 } ] }
	] } }
};
function by(snapshot, m, d) { return filter(snapshot.devices, r => r.mac == m && r.dev == (d || dev))[0]; }
let first = inventory(s);
s.mld = replace(dump, '290500', '322500');
let next = inventory(s, first.counters);
let phone = by(next, mld), laptop = by(next, a);
assert(length(phone.links) == 2 && !by(next, l2) && !by(next, l5), 'one device');
assert(phone.links[0].delta == 0 && phone.links[1].delta == 32000 && phone.can_target, 'per-link counters');
assert(!length(parse_mld(substr(dump, 0, length(dump)-45))), 'truncated SDK reply');
assert(length(phone.addresses) == 6 && phone.addresses[-1].iaid == 42, 'NDP and IA_NA');
assert(!by(next, null).can_target && by(next, null).addresses[0].iaid == 43, 'DUID reuse');
let disputed = inventory({ ...s, neigh: [ { dev, lladdr: a, dst: '2001:db8:0:1::28', state: [ 'REACHABLE' ] } ] });
assert(by(disputed, null).addresses[0].state == 'mismatch' &&
	!length(filter(by(disputed, a).addresses, ip => ip.duid)), 'DUID mismatch stays unlinked');
assert(laptop.can_target && length(laptop.addresses) == 2, 'manual dual-stack');
assert(by(next, b).state == 'stale' && by(next, b).addresses[0].state == 'reused', 'expired/reused');
assert(!by(next, c1).can_target && by(next, c1).state == 'unknown', 'binding is not live');
assert(!by(next, '02:00:00:00:01:08') && !by(next, '02:00:00:00:01:99'), 'upstream and self');
assert(length(by(next, '02:00:00:00:01:04').addresses) == 0, 'MAC only');
assert(!by(next, '02:00:00:00:02:06', 'br-lan.20').can_target, 'VLAN isolation');
let split_links = inventory({ ...s, mld: '' });
assert(by(split_links, l2) && by(split_links, l5) && !by(split_links, l5).can_target, 'missing MLD proof');
let conflict = inventory({ ...s, mld: dump + replace(dump, mld, '02:00:00:00:11:01') });
assert(by(conflict, l2) && !by(conflict, mld).can_target, 'conflicting records');
let vlan = inventory({ ...s, fdb: [ ...s.fdb, { mac: a, master: dev, ifname: 'lan3', vlan: 20, updated: 1 } ] });
assert(!by(vlan, a).can_target, 'same MAC in two domains');
let affiliated = inventory({ ...s, saved: [ l5 ] });
assert(by(affiliated, l5).ambiguous && !by(affiliated, l5).can_target && length(by(affiliated, mld).links) == 2,
	'previously independent ACL still removable');
let old = inventory({ ...s, neigh: [], fdb: [ { mac: mld, master: dev, ifname: 'ra0', updated: 500 } ] });
assert(!by(old, mld).can_target, 'association cannot reactivate stale routing evidence');
assert(!mac('01:00:00:00:00:00') && !mac('00:00:00:00:00:00'), 'unicast only');
print('PASS passive IPv4, NDP, DUID/IAID, old leases, MLD, counters, VLAN\n');

let isolated = { ...s, aps: [], fdb: [], mld: '', hosts: [], dhcp6: {}, leases: [],
	nets: { 'br-lan': s.nets[dev] }, neigh: [ s.neigh[1] ] };
let otherLease = '1800001200 ' + a + ' 198.51.100.91 guest-only *';
let dual = inventory({ ...isolated, leases: [ otherLease ] });
assert(!by(dual, a).name && length(by(dual, a).addresses) == 1 && !by(dual, a).can_target &&
	by(dual, a, 'config').ambiguous, 'foreign lease cannot name an IPv6-only host');
let overlap = { ...isolated, leases: [ '1800001200 ' + a + ' 192.0.2.91 Guest *' ],
	networks: { lan: { dev, ranges: s.nets[dev].ranges }, guest: { dev: 'br-guest', ranges: s.nets[dev].ranges } } };
assert(!by(inventory(overlap), a).can_target, 'overlapping subnets need interface evidence');
let lease = { line: overlap.leases[0], instance: 'private', allow: [ 'guest' ] };
assert(!by(inventory({ ...overlap, leases: [ lease ] }), a).name, 'foreign dnsmasq instance');
lease.allow = [ 'lan' ];
let scoped = by(inventory({ ...overlap, leases: [ lease ] }), a);
assert(scoped.name == 'Guest' && scoped.addresses[1].instance == 'private' && scoped.can_target, 'scoped lease');
let binding = inventory({ ...isolated, hosts: [ { ip: '198.51.100.91', mac: a, name: 'other' } ] });
assert(!by(binding, a).name && !by(binding, a).can_target, 'foreign binding');
let claim = { iaid: 1, flags: [ 'bound' ], valid: 120, 'ipv6-addr': [ { address: s.neigh[1].dst, 'valid-lifetime': 120 } ] };
let dispute = inventory({ ...isolated, dhcp6: { 'br-lan': { leases: [
	{ ...claim, duid: '000400000000000000000000000000000001', hostname: 'one' },
	{ ...claim, duid: '000400000000000000000000000000000002', hostname: 'two' }
] } } });
assert(!by(dispute, a).can_target && !by(dispute, a).name && length(by(dispute, a).addresses) == 1 &&
	length(dispute.devices) == 3, 'two live DUIDs claiming one address');
print('PASS untrusted and overlapping leases, dnsmasq scope, static binding, DUID conflicts\n');

let radio = { ...s.aps[0], stations: [ { mac: l2 } ] };
let oneAp = { ...isolated, aps: [ radio ], neigh: [] };
let baseline = inventory(oneAp);
radio.stations[0] = { mac: l2, tx: { bytes: 2300 }, rx: { bytes: 1200 } };
let resumed = inventory(oneAp, baseline.counters);
assert(by(resumed, l2).links[0].delta === null, 'counter gap');
radio.stations[0].tx.bytes += 10;
assert(by(inventory(oneAp, resumed.counters), l2).links[0].delta == 10, 'new baseline');
radio.stations[0].tx.bytes = 0;
assert(by(inventory(oneAp, resumed.counters), l2).links[0].delta === null, 'reset counter');
radio.stations[0].tx.bytes = 3000;
let mldCount = inventory({ ...oneAp, mld: dump });
let switched = inventory({ ...oneAp, mld: replace(dump, 'bytes send=1500', 'missing') }, mldCount.counters);
assert(by(switched, mld).links[0].delta === null, 'MLD to iwinfo source switch');
print('PASS same-source deltas, gaps, resets, SDK fallback\n');

let g = { '.name': 'core', enabled: '1', node: 'auto', acl_enable: '0', dns_redirect: '0', client_proxy: '1' };
let f = { tcp_proxy_way: 'tproxy', prefer_nft: '1', ipv6_tproxy: '1' };
let nodes = [
	{ '.name': 'auto', protocol: '_urltest', type: 'sing-box', remarks: 'Auto' },
	{ '.name': 'edge', protocol: 'socks', type: 'sing-box', address: '198.51.100.1', port: '1080', remarks: 'Lab' },
	{ '.name': 'route', protocol: '_shunt', type: 'sing-box', remarks: 'Video' },
	{ '.name': 'redact', protocol: 'socks', type: 'sing-box', remarks: 'https://secret.invalid', address: '127.0.0.1', password: 'secret', port: '1081' }
];
let rules = {}, run = { USE_TABLES: 'nftables', ACL_GLOBAL_node: 'auto' };
let u = {
	get_all: (name, k) => k == '@global[0]' ? g : f,
	foreach: (name, t, fn) => { for (let r in (t == 'nodes' ? nodes : values(rules))) fn(r); },
	get: (name, k) => rules[k],
	set: (name, k, field, v) => {
		if (field == 'acl_rule') rules[k] = { '.name': k };
		else if (k == 'core') g[field] = v;
		else rules[k][field] = v;
		return true;
	},
	delete: (name, k, field) => { if (field) delete g[field]; else delete rules[k]; return true; },
	commit: () => true
};
let read = () => inspect(u, true, run);
function choose(r, choice) {
	let p = read();
	let err = plan(u, p, r, dev, { mac: r.mac, id: r.id, choice, before: p.ours[r.mac] || 'inherit' });
	if (!err) stage(u, p, r.mac, choice);
	return err;
}
assert(inspect(u, false, {}).issue == 'absent' && !read().issue, 'optional PassWall');
f.ipv6_tproxy = '0';
assert(read().issue == 'profile', 'no device policy without IPv6 interception');
f.ipv6_tproxy = '1';
g.enabled = '0';
assert(choose(laptop, 'edge') == 'disabled' && !length(rules), 'no global activation');
g.enabled = '1';
assert(!match(sprintf('%J', read().nodes), /secret|198\.51/), 'no credentials');
assert(choose(laptop, 'invalid') == 'missing' && choose(by(next, c1), 'direct') == 'identity', 'validation');
rules.other = { '.name': 'other', enabled: '1', sources: '192.0.2.0/24' };
assert(choose(laptop, 'direct') == 'conflict' && g.acl_enable == '0', 'broad rule');
rules.other.sources = b;
assert(choose(laptop, 'direct') == 'dormant', 'dormant rule');
delete rules.other;
assert(!choose(laptop, 'direct') && g.acl_enable == '1', 'first ACL');
rules[section(a)].proxy_mode_preset = 'custom';
assert(read().ours[a] == 'direct', 'PassWall default script custom preset');
delete rules[section(a)].proxy_mode_preset;
assert(read().ours[a] == 'direct', 'previously owned ACL');
rules[section(a)].proxy_mode_preset = 'global';
assert(!read().ours[a], 'protect edited preset');
rules[section(a)].proxy_mode_preset = 'custom';
g.acl_enable = '0';
assert(choose(phone, 'route') == 'dormant', 'respect manual ACL shutdown');
g.acl_enable = '1';
let preserved = sprintf('%J', rules[section(a)]);
assert(!choose(phone, 'route') && !choose(phone, 'edge'), 'shunt and pinned node');
assert(rules[section(mld)].sources == mld && !rules[section(l5)], 'only the routed MAC');
assert(sprintf('%J', rules[section(a)]) == preserved && g.node == 'auto', 'other device and global unchanged');
function changeRoute(choice, route, before, before_route) {
	let p = read();
	let err = plan(u, p, phone, dev, { mac: phone.mac, id: phone.id, choice, before, route, before_route });
	if (!err) stage(u, p, phone.mac, choice, route);
	return err;
}
assert(changeRoute('direct', 'all', 'edge') == 'profile', 'reject contradictory policy');
assert(changeRoute('route', 'all', 'edge') == 'endpoint', 'reject direct or missing default');
nodes[2].default_node = 'auto';
assert(destination(read(), 'route', 'all') == 'auto', 'shunt with URLTest fallback');
assert(!changeRoute('inherit', 'all', 'edge'), 'all via global exit');
assert(rules[section(mld)].node == 'default' && read().routes[mld] == 'all', 'track global exit');
assert(changeRoute('inherit', 'split', 'inherit') == 'changed', 'reject stale mode');
assert(!changeRoute('inherit', 'split', 'inherit', 'all') && g.node == 'auto', 'only mode changes');
assert(!changeRoute('edge', 'follow', 'inherit', 'split') && !rules[section(mld)].novax_route, 'legacy shape');

nodes = filter(nodes, n => n['.name'] != 'edge');
assert(describe(phone, read(), dev).missing, 'lost node');
assert(!choose(phone, 'inherit') && !choose(laptop, 'inherit') && g.acl_enable == '0' && !length(rules), 'reversible');
g.acl_enable = '1';
rules[section(a)] = { '.name': section(a), ...rule(a, 'direct'), extra: 'edited' };
assert(choose(laptop, 'direct') == 'conflict' && rules[section(a)].extra == 'edited', 'external edit');
print('PASS MAC-only ACLs, direct, shunt, inheritance, conflict and missing-node gates\n');
