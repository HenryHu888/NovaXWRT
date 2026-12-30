'use strict';

import { readfile, access } from 'fs';
import { mac } from 'novax.inventory';

export function section(m) {
	return 'nxdev_' + replace(m, /:/g, '');
}

function valid_id(s) {
	return type(s) == 'string' && !!match(s, /^[a-zA-Z0-9_]{1,64}$/) &&
		!(s in [ 'default', 'direct', 'inherit', 'GLOBAL' ]);
}

function node_name(n) {
	let value = n.remarks;
	if (type(value) != 'string' || length(value) > 80 ||
	    match(value, /[[:cntrl:]@\/<>\\?=:&%]/) || match(value, /[a-zA-Z0-9_-]{24}/))
		return '';
	for (let field in [ 'address', 'password', 'uuid', 'username', 'token', 'private_key' ])
		if (n[field] && index(value, n[field]) >= 0) return '';
	return trim(value);
}

// The exact shape is our ownership boundary. If the administrator edited it
// in PassWall, treat it as external instead of destroying their changes.
export function rule(m, choice, route) {
	let direct = choice == 'direct';
	let fields = {
		novax_owner: 'devices_v1', remarks: section(m), enabled: '1', interface: 'lan', proxy_mode_preset: 'custom',
		sources: m, mode: direct ? '0' : '1', use_global_config: '0',
		tcp_no_redir_ports: direct ? '1:65535' : '53,853',
		udp_no_redir_ports: direct ? '1:65535' : '53,853'
	};
	if (!direct) fields.node = choice == 'inherit' ? 'default' : choice;
	if (route in [ 'all', 'split' ]) fields.novax_route = route;
	return fields;
}

function owned(r) {
	let m = mac(r.sources);
	let route = r.novax_route ?? 'follow';
	if (!(route in [ 'all', 'split', 'follow' ]) || !m || r['.name'] != section(m)) return;
	if (r.mode == '0' && route != 'follow') return;
	let inherit = r.node == 'default' && route != 'follow';
	if (r.mode != '0' && !inherit && !valid_id(r.node)) return;
	let choice = r.mode == '0' ? 'direct' : inherit ? 'inherit' : r.node, expected = rule(m, choice, route);
	// PassWall's package defaults fill this on the next package install.
	if (r.proxy_mode_preset == null) delete expected.proxy_mode_preset;
	for (let k, v in expected) if (r[k] !== v) return;
	for (let k in r) if (substr(k, 0, 1) != '.' && expected[k] == null) return;
	return { mac: m, choice, route };
}

// Non-MAC sources can overlap a device after renumbering. A shared
// interface, IP, CIDR, range or set is not safe to reorder automatically.
export function inspect(c, installed, runtime) {
	let g = c.get_all('passwall', '@global[0]') || {};
	let f = c.get_all('passwall', '@global_forwarding[0]') || {};
	let p = {
		installed, active: g.enabled == '1', global: g.node, acl: g.acl_enable == '1',
		ours: {}, routes: {}, external: {}, nodes: {}, config: g, running: runtime,
		issue: '', broad: false, dormant: false, foreign: 0
	};
	c.foreach('passwall', 'acl_rule', r => {
		let self = owned(r);
		if (self) {
			p.ours[self.mac] = self.choice;
			p.routes[self.mac] = self.route;
			return;
		}
		if (r.enabled != '1') return;
		p.foreign++;
		if (!p.acl) p.dormant = true;
		let sources = type(r.sources) == 'array' ? r.sources : split(trim(r.sources || ''), /\s+/);
		if (!length(sources)) p.broad = true;
		for (let value in sources) {
			let m = mac(value);
			if (!m) p.broad = true;
			else p.external[m] = true;
		}
	});
	// A user may have disabled ACLs in PassWall after creating device
	// rules. Do not silently reactivate those other devices.
	if (!p.acl && length(p.ours)) p.dormant = true;
	let groups = [], count = 0;
	c.foreach('passwall', 'nodes', n => {
		let id = n['.name'];
		if (!valid_id(id) || n.type != 'sing-box' || !n.protocol || n.fakedns == '1') return;
		let shunt = n.protocol == '_shunt';
		let info = { id, label: node_name(n) || id, shunt };
		if (shunt && valid_id(n.default_node)) info.fallback = n.default_node;
		if (shunt || n.protocol == '_urltest') {
			push(groups, info);
		} else if (substr(n.protocol, 0, 1) != '_' && n.address &&
		           match(n.port || '', /^[0-9]{1,5}$/) && int(n.port) >= 1 && int(n.port) <= 65535) {
			p.nodes[id] = info;
			count++;
		}
	});
	if (count)
		for (let n in groups) p.nodes[n.id] = n;
	if (!installed) p.issue = 'absent';
	else if (!p.active) p.issue = count ? 'disabled' : 'empty';
	else if (!count) p.issue = 'empty';
	else if (!p.nodes[p.global]) p.issue = 'global';
	else if (f.tcp_proxy_way != 'tproxy' || f.prefer_nft != '1' || f.ipv6_tproxy != '1' ||
	         g.dns_redirect != '0' || g.dnsmasq_dns_redirect || g.flush_set == '1' ||
	         c.get('dhcp', '@dnsmasq[0]', 'dns_redirect') == '1' ||
	         g.client_proxy != '1' || g.tcp_proxy_mode == 'disable' || g.udp_proxy_mode == 'disable') p.issue = 'profile';
	else if (runtime.ACL_GLOBAL_node != p.global || runtime.USE_TABLES != 'nftables') p.issue = 'stopped';
	return p;
}

export function running() {
	// Never source the runtime file or expose it to LuCI.
	let result = {};
	for (let line in split(readfile('/tmp/etc/passwall/var', 262144) || '', '\n')) {
		let m = match(line, /^(USE_TABLES|ACL_(GLOBAL|nxdev_[a-f0-9]{12})_(node|redir_port))=['"]?([a-zA-Z0-9_]+)['"]?$/);
		if (m) result[m[1]] = m[4];
	}
	return result;
}

export function read_policy(c) {
	let p = inspect(c, access('/etc/init.d/passwall') && access('/etc/config/passwall') &&
		access('/usr/share/passwall/app.sh'), running());
	if (!p.issue && (!match(readfile('/usr/share/passwall/app.sh') || '', /devices_v1/) ||
	    !match(readfile('/usr/share/passwall/nftables.sh') || '', /devices_v1/))) p.issue = 'profile';
	return p;
}

// Separate destination policy from the egress selection. A full-proxy
// ACL must never let a shunt select one of its direct branches.
export function destination(p, choice, route) {
	if (choice == 'direct' || (choice == 'inherit' && (!route || route == 'follow'))) return choice;
	let selected = choice == 'inherit' ? p.global : choice;
	let node = p.nodes[selected];
	if (!node) return null;
	if (route == 'all' && node.shunt) {
		if (!node.fallback || !p.nodes[node.fallback] || p.nodes[node.fallback].shunt) return null;
		return node.fallback;
	}
	return selected;
}

export function describe(r, p, lan) {
	let m = r.mac, mine = lan && lan == r.dev ? p.ours[m] : null;
	let overlap = !!(p.broad || p.external[m]);
	for (let l in r.links) if (p.external[l.mac] || (p.ours[l.mac] && l.mac != m)) overlap = true;
	let issue = p.issue || (overlap ? 'conflict' : p.dormant ? 'dormant' : !r.can_target ? 'identity' : '');
	let route = (mine && p.routes[m]) || 'follow';
	let target = mine ? destination(p, mine, route) : null;
	let missing = mine && !target;
	return {
		choice: mine || 'inherit', route, issue, external: overlap, missing: !!missing,
		inactive: !!(mine && (p.issue || !p.acl || missing ||
			(mine != 'direct' && p.running['ACL_' + section(m) + '_node'] != target)))
	};
}

export function plan(c, p, row, lan, args) {
	let m = mac(args.mac), choice = args.choice;
	if (!m || m != args.mac || !row || row.mac != m || row.dev != lan || args.id != row.id) return 'identity';
	let current = describe(row, p, lan);
	let route = args.route || 'follow';
	if (!(route in [ 'follow', 'split', 'all' ]) || (choice == 'direct' && route != 'follow')) return 'profile';
	if (current.choice !== args.before || current.route !== (args.before_route || 'follow') ||
	    (current.choice == choice && current.route == route)) return 'changed';
	let key = section(m);
	if (c.get('passwall', key) && !p.ours[m]) return 'conflict';
	if (choice == 'inherit' && route == 'follow') return p.ours[m] && p.installed ? '' : 'changed';
	if (current.issue) return current.issue;
	if (choice != 'inherit' && choice != 'direct' && (!valid_id(choice) || !p.nodes[choice])) return 'missing';
	if (!destination(p, choice, route)) return 'endpoint';
	return '';
}

export function stage(c, p, m, choice, route) {
	let key = section(m), g = p.config['.name'];
	function set(id, k, v) { assert(c.set('passwall', id, k, v), 'write'); }
	if (p.ours[m]) assert(c.delete('passwall', key), 'delete');
	if (choice != 'inherit' || route in [ 'split', 'all' ]) {
		if (!p.acl) {
			set(g, 'novax_acl_before', p.config.acl_enable == null ? 'unset' : 'off');
			set(g, 'acl_enable', '1');
		}
		assert(c.set('passwall', key, 'acl_rule'), 'create');
		for (let k, v in rule(m, choice, route)) set(key, k, v);
	} else if (length(p.ours) == 1 && p.config.novax_acl_before in [ 'unset', 'off' ]) {
		// Never turn off independently enabled ACLs added since our first write.
		if (!p.foreign && p.acl) {
			if (p.config.novax_acl_before == 'unset') assert(c.delete('passwall', g, 'acl_enable'), 'reset');
			else set(g, 'acl_enable', '0');
		}
		assert(c.delete('passwall', g, 'novax_acl_before'), 'reset');
	}
	assert(c.commit('passwall'), 'commit');
}
