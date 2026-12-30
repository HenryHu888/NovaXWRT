// Called only by novax-device-apply with both native PassWall locks held.
'use strict';

import { readfile, writefile, rename, mkdir, unlink, popen, access } from 'fs';
import { cursor } from 'uci';
import { collect } from 'novax.collect';
import { read_policy, section, plan, stage, running, destination } from 'novax.policy';

const dir = '/var/run/novax-devices-job';
const file = '/etc/config/passwall';
const temp = '/etc/config/.novax-passwall';

function unchanged(before) {
	if (access('/var/run/novax-job') || access('/var/run/uci/passwall') || readfile(file) !== before) return false;
	let c = cursor();
	for (let name in [ 'passwall', 'dhcp', 'firewall', 'network' ])
		if (length(c.changes(name))) return false;
	return true;
}

function install(before, after) {
	if (writefile(temp, after) == length(after) && readfile(temp) === after && unchanged(before) && rename(temp, file))
		return true;
	unlink(temp);
	return false;
}

const dnsState = '/var/run/v6dns-policy.state';

function restart(dns) {
	// Same restart sequence as /etc/init.d/passwall, already inside its locks.
	if (system('PASSWALL_RESTART=1 /usr/share/passwall/app.sh stop') != 0 ||
	    system('/usr/share/passwall/app.sh start') != 0) return false;
	if (!dns) return true;
	dns.before = readfile(dnsState);
	return system('/usr/sbin/v6dns-policy-apply sync') == 0;
}

function chain(name) {
	let f = popen('nft list chain inet passwall ' + name);
	if (!f) return '';
	let data = f.read(1024 * 1024);
	return f.close() == 0 ? (data || '') : '';
}

function paths() {
	return [ split(chain('PSW_MANGLE'), '\n'), split(chain('PSW_MANGLE_V6'), '\n') ];
}

function listeners() {
	let ports = { tcp: {}, udp: {} };
	for (let proto in [ 'tcp', 'udp' ]) {
		for (let suffix in [ '', '6' ]) {
			for (let line in split(readfile('/proc/net/' + proto + suffix) || '', '\n')) {
				let fields = split(trim(line), /\s+/);
				if (fields[3] != (proto == 'tcp' ? '0A' : '07')) continue;
				let m = match(fields[1] || '', /^[0-9A-Fa-f]+:([0-9A-Fa-f]{4})$/);
				if (m) ports[proto][int(m[1], 16)] = true;
			}
		}
	}
	return ports;
}

function forwards(line, port) {
	return !!port && index(line, 'tproxy ') >= 0 && index(line, 'to :' + port + ' ') >= 0;
}

function defaults(rules, port, ports) {
	if (!ports.tcp[port] || !ports.udp[port]) return false;
	let ok = {};
	for (let line in rules) {
		let proto = match(line, /(ip protocol|meta l4proto) (tcp|udp)/);
		if (!proto || !forwards(line, port) || index(line, 'comment "默认"') < 0 ||
		    match(line, /\b(iif|iifname|saddr|daddr|ether|sport|dport)\b/)) continue;
		ok[proto[2]] = true;
	}
	return ok.tcp && ok.udp;
}

// Compare the active manual ACLs, retaining ports, marks, actions and order.
// Kernel counters change while the policy is being applied.
function manual(prior, rules, dns, ports) {
	if (!prior.acl || !length(prior.external)) return '';
	let lines = [ ...rules[0], ...split(dns, '\n'), ...rules[1] ];
	let result = [];
	for (let m in prior.external) {
		let found = false;
		for (let line in lines) {
			if (index(lc(line), m) < 0) continue;
			let forward = match(line, /(ip protocol|meta l4proto) (tcp|udp).*tproxy .*to :([0-9]+) /);
			if (forward && !ports[forward[2]][forward[3]]) return null;
			push(result, replace(trim(line), /counter packets [0-9]+ bytes [0-9]+/g, 'counter'));
			found = true;
		}
		if (!found) return null;
	}
	return join('\n', result);
}

function rule_active(m, choice, lan, v, rules, dns, ports, route) {
	let key = section(m);
	if (index(dns, key) >= 0) return false;
	let ours = filter(rules, line => index(line, 'comment "' + key + '"') >= 0);
	if (choice == 'inherit') return !length(ours);
	let port = v['ACL_' + key + '_redir_port'];
	if (choice != 'direct' && (v['ACL_' + key + '_node'] != choice || !ports.tcp[port] || !ports.udp[port])) return false;
	let ok = {}, white = false, capture = {};
	for (let line in ours) {
		if (match(line, /@psw_white/)) white = true;
		if (route == 'all' && match(line, /@psw_(white|chn|shunt)/)) return false;
		if (index(line, 'ether saddr') < 0 || index(lc(line), m) < 0 ||
		    (index(line, 'iifname "' + lan + '"') < 0 && index(line, 'iifname ' + lan + ' ') < 0)) return false;
		let proto = match(line, /(ip protocol|meta l4proto) (tcp|udp)/);
		if (!proto) continue;
		if (index(line, 'jump PSW_RULE') >= 0 && index(line, 'daddr') < 0) capture[proto[2]] = true;
		if (choice == 'direct' && index(line, 'tproxy') >= 0) return false;
		if (choice == 'direct' ? index(line, 'return') >= 0 && index(line, 'dport') < 0 :
		    forwards(line, port)) ok[proto[2]] = true;
	}
	if (route == 'split' && !white) return false;
	if (route == 'all' && (!capture.tcp || !capture.udp)) return false;
	return ok.tcp && ok.udp;
}

function verify(m, choice, lan, expect_dns, prior, route) {
	let v = running(), c = cursor(), g = c.get('passwall', '@global[0]', 'node');
	if (!g || g != prior.global || v.ACL_GLOBAL_node != g || v.USE_TABLES != 'nftables')
		return false;
	let ports = listeners();
	if (expect_dns) {
		let state = readfile(dnsState) || '';
		if (state == expect_dns.before) return false;
		if (expect_dns.disabled) {
			if (index(state, 'disabled ') != 0) return false;
		} else if (index(state, 'ok ') != 0 || index(state, 'passwall_socks=1') < 0 ||
		           !ports.tcp[expect_dns.socks] || !ports.tcp[expect_dns.port] ||
		           !ports.udp[expect_dns.port] || !ports.udp[53] || !ports.tcp[53]) return false;
	}
	let both = paths(), dns = chain('PSW_DNS');
	if (!dns || manual(prior, both, dns, ports) !== prior.manual) return false;
	for (let rules in both) {
		if (!defaults(rules, v.ACL_GLOBAL_redir_port, ports) ||
		    !rule_active(m, choice, lan, v, rules, dns, ports, route)) return false;
		if (!prior.acl) continue;
		for (let other, selected in prior.ours) {
			if (other == m) continue;
			let target = destination(prior, selected, prior.routes?.[other]);
			if (!target) continue;
			if (!rule_active(other, target, lan, v, rules, dns, ports, prior.routes?.[other])) return false;
		}
	}
	return true;
}

function activated(a, lan, dns, prior) {
	try {
		if (!restart(dns)) return false;
		for (let i = 0; i < 5; i++) {
			if (verify(a.mac, destination(prior, a.choice, a.route), lan, dns, prior, a.route)) return true;
			sleep(1000);
		}
	} catch (e) {}
	return false;
}

// New paths must not inherit hardware entries or conntrack marks from
// old device policy. Limit cleanup to this MAC and its observed sources.
function reroute(row) {
	let ips = [];
	for (let addr in row.addresses)
		if (addr.src == 'ARP' && length(iptoarr(addr.ip)) == 4) push(ips, addr.ip);
	if (length(ips) && system(['/usr/sbin/xwrt6ctl', 'revoke', 'out4', ...uniq(ips)]) != 0) return false;
	if (system(['/usr/sbin/xwrt-ipv6', 'reroute', row.mac]) != 0) return false;
	let hnat = '/sys/kernel/debug/hnat/hnat_entry';
	if (access(hnat)) {
		// The translated WAN half need not contain the client's MAC.
		for (let cmd in [ '8 ' + row.mac, ...map(uniq(ips), ip => '9 ' + ip) ])
			if (writefile(hnat, cmd) != length(cmd)) return false;
	}
	return true;
}

function apply() {
	let a = json(readfile(dir + '/request')), original = readfile(file);
	if (!original || !unchanged(original)) return 'changed';
	let c = cursor(), p = read_policy(c);
	let snap = collect(c, keys(p.ours));
	let row = filter(snap.devices, r => r.id == a.id)[0];
	let issue = plan(c, p, row, snap.lan, a);
	if (issue) return issue;
	if (!match(readfile('/usr/share/passwall/app.sh') || '', /devices_v1/) ||
	    !match(readfile('/usr/share/passwall/nftables.sh') || '', /devices_v1/)) return 'profile';
	let loaded = p.running.ACL_GLOBAL_node;
	if (p.issue && loaded) return p.issue;
	let dns;
	if (loaded) {
		let ports = listeners(), both = paths();
		for (let rules in both)
			if (!defaults(rules, p.running.ACL_GLOBAL_redir_port, ports)) return 'stopped';
		p.manual = manual(p, both, chain('PSW_DNS'), ports);
		if (p.manual == null || p.broad) return 'conflict';
		if (access('/usr/sbin/v6dns-policy-apply')) {
			dns = { disabled: c.get('v6dns_policy', 'global', 'enabled') == '0',
				port: c.get('v6dns_policy', 'global', 'mosdns_port') || '5335',
				socks: p.config.node_socks_port || '1070' };
		} else if (index(readfile(dnsState) || '', 'passwall_socks=1') >= 0) return 'profile';
	}
	if (!mkdir(dir + '/delta', 0700) || writefile(dir + '/passwall', original) != length(original)) return 'storage';
	let staged = cursor(dir, dir + '/delta', '');
	assert(staged.load('passwall'), 'copy');
	stage(staged, p, a.mac, a.choice, a.route);
	let proposed = readfile(dir + '/passwall');
	if (!proposed || !install(original, proposed)) return 'changed';
	// Removal is also available while the service is disabled. Never start it.
	let guard = '/etc/init.d/xwrt-passwall-guard start';
	if (!loaded) {
		if (system(guard) == 0 && reroute(row)) return 'saved';
		if (!install(proposed, original)) return 'concurrent';
		return system(guard) == 0 ? 'restored' : 'verify';
	}
	if (activated(a, snap.lan, dns, p) && reroute(row))
		return readfile(file) === proposed ? 'applied' : 'concurrent';
	// An unrelated editor must win over the rollback.
	if (!install(proposed, original)) return 'concurrent';
	let before = p.acl && p.ours[a.mac] ? p.ours[a.mac] : 'inherit';
	let restored = activated({ mac: a.mac, choice: before, route: p.routes?.[a.mac] }, snap.lan, dns, p) && reroute(row);
	return readfile(file) !== original ? 'concurrent' : restored ? 'restored' : 'verify';
}

let result = 'storage';
try { result = apply(); } catch (e) {}
writefile(dir + '/result', result);
