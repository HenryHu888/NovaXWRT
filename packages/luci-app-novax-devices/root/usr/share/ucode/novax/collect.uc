'use strict';

import { readfile, popen, access, readlink } from 'fs';
import { connect } from 'ubus';
import { inventory, mac } from 'novax.inventory';

function name(s) {
	return type(s) == 'string' && !!match(s, /^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,14}$/);
}

function output(command) {
	let f = popen('timeout 2 ' + command + ' 2>/dev/null');
	if (!f) return null;
	let data = f.read(1024 * 1024);
	return f.close() == 0 ? data : null;
}

function table(command, errors, source) {
	try {
		let rows = json(output(command));
		if (type(rows) == 'array') return rows;
	} catch (e) {}
	push(errors, source);
	return [];
}

function arp_fallback() {
	let rows = [];
	for (let line in split(readfile('/proc/net/arp') || '', '\n')) {
		let f = split(trim(line), /\s+/);
		if (f[2] == '0x2' && mac(f[3]))
			push(rows, { dev: f[5], lladdr: f[3], dst: f[0], state: [ 'STALE' ] });
	}
	return rows;
}

function call(bus, object, method, args) {
	try { return bus?.call(object, method, args || {}) || {}; } catch (e) {}
	return {};
}

function scopes(c, bus) {
	let trusted = { lan: true }, nets = {}, networks = {}, lan;
	c.foreach('firewall', 'zone', z => {
		if (z.name != 'lan') return;
		for (let n in (type(z.network) == 'array' ? z.network : split(z.network || '', /\s+/)))
			if (n && !match(n, /^(w?wan[0-9]*)$/)) trusted[n] = true;
	});
	for (let iface in call(bus, 'network.interface', 'dump').interface) {
		let d = iface.l3_device || iface.device;
		if (!name(d) || d == 'lo') continue;
		networks[iface.interface] = { dev: d, ranges: iface['ipv4-address'] || [] };
		if (!trusted[iface.interface]) continue;
		if (iface.interface == 'lan') lan = d;
		nets[d] = {
			name: iface.interface, ranges: iface['ipv4-address'] || [],
			filtered: trim(readfile('/sys/class/net/' + d + '/bridge/vlan_filtering') || '') == '1'
		};
	}
	return { lan, nets, networks };
}

function interfaces(value) {
	return type(value) == 'array' ? value : value ? split(trim(value), /\s+/) : [];
}

function wireless(bus, s, c) {
	let devs = {}, mlo = false, ctl;
	c.foreach('wireless', 'wifi-iface', w => {
		if (w.mode == 'ap' && w.disabled != '1' && w.mlo == '1') mlo = true;
	});
	// Read APs only. ApCli is the upstream in WISP mode.
	for (let radio, status in call(bus, 'network.wireless', 'status')) {
		for (let i in status.interfaces) {
			if (!name(i.ifname) || i.config?.mode != 'ap') continue;
			for (let d, net in s.nets) {
				let nw = i.config.network;
				if (nw == net.name || (type(nw) == 'array' && net.name in nw))
					devs[i.ifname] = d;
			}
		}
	}
	// The SDK may expose the real VIF separately from the MLD netdev.
	for (let d in call(bus, 'iwinfo', 'devices').devices) {
		if (!name(d) || devs[d]) continue;
		let path = readlink('/sys/class/net/' + d + '/master');
		let parent = path ? split(path, '/')[-1] : d;
		if (s.nets[parent]) devs[d] = parent;
	}
	for (let d in slice(keys(devs), 0, 16)) {
		let info = call(bus, 'iwinfo', 'info', { device: d });
		if (info.mode && !(lc(info.mode) in [ 'master', 'ap' ])) continue;
		let bssid = mac(info.bssid) || mac(trim(readfile('/sys/class/net/' + d + '/address') || ''));
		if (!info.mode && !info.channel) continue;
		let stations = call(bus, 'iwinfo', 'assoclist', { device: d }).results;
		if (!stations) push(s.errors, 'iwinfo');
		let band = info.frequency >= 5925 ? '6g' : (info.frequency > 4000 ? '5g' : (info.frequency > 2000 ? '2g' : ''));
		push(s.aps, { dev: devs[d], ifname: d, bssid, band, mode: info.htmode,
			channel: info.channel, stations: stations || [] });
		if (!ctl || match(d, /^ra[x0-9]/)) ctl = d;
	}
	if (mlo && ctl && access('/usr/sbin/mwctl')) {
		s.mld = output('/usr/sbin/mwctl dev ' + ctl + ' dump con_sta_mld all');
		if (!s.mld) push(s.errors, 'MLD');
	}
}

export function collect(c, saved, previous) {
	let bus = connect(null, 1), errors = [];
	let s = { ...scopes(c, bus), errors, leases: [], hosts: [], aps: [], saved, now: time() };
	if (!s.lan) push(errors, 'LAN');
	s.neigh = table('ip -j -s neigh show', errors, 'NDP');
	if ('NDP' in errors) s.neigh = arp_fallback();
	s.fdb = table('bridge -j -s fdb show', errors, 'FDB');
	let files = {}, instances = {}, pools = [];
	c.foreach('dhcp', 'dhcp', pool => {
		if (pool.interface && pool.ignore != '1' && pool.dhcpv4 != 'disabled') push(pools, pool);
	});
	c.foreach('dhcp', 'dnsmasq', section => {
		let instance = section['.name'] || 'dnsmasq';
		let origin = instances[instance] = {
			instance, allow: interfaces(section.interface), deny: interfaces(section.notinterface),
			pools: map(filter(pools, p => !p.instance || p.instance == instance), p => p.interface)
		};
		if (length(pools) && !length(origin.pools)) origin.shared = true;
		let file = section.leasefile || '/tmp/dhcp.leases';
		if (match(file, /^\/(tmp|var\/run)\/[a-zA-Z0-9_.-]+$/))
			files[file] = files[file] ? { shared: true } : origin;
	});
	if (!length(instances)) files['/tmp/dhcp.leases'] = {};
	for (let f, origin in files) {
		let data = readfile(f, 262144);
		if (data) for (let line in split(trim(data), '\n')) if (line) push(s.leases, { ...origin, line });
	}
	c.foreach('dhcp', 'host', host => {
		let origin = host.instance ? instances[host.instance] || { shared: true } : null;
		push(s.hosts, { ...host, origin });
	});
	s.dhcp6 = call(bus, 'dhcp', 'ipv6leases').device || {};
	wireless(bus, s, c);
	if (bus) bus.disconnect();
	let snap = inventory(s, previous);
	return { ...snap, errors, now: s.now, lan: s.lan };
}
