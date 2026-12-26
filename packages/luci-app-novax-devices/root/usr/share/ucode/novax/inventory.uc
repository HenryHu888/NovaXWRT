// Passive evidence only. A scope is a netifd L3 device, optionally a bridge VID.
'use strict';

export function mac(s) {
	if (type(s) != 'string' || !match(s, /^[0-9a-fA-F][02468aceACE](:[0-9a-fA-F]{2}){5}$/) ||
	    s == '00:00:00:00:00:00') return null;
	return lc(s);
}

function address(s) {
	if (type(s) != 'string') return null;
	let v = iptoarr(s);
	if (!v || v[0] == 255 || (length(v) == 4 && (!v[0] || v[0] >= 224))) return null;
	return arrtoip(v);
}

function label(s) {
	return type(s) == 'string' && s != '*' && length(s) <= 128 &&
		!match(s, /[[:cntrl:]]/) ? trim(s) : '';
}

function words(s) {
	return type(s) == 'array' ? s : split(trim(s || ''), /\s+/);
}

// Ethernet DUID-LL/LLT can disprove a proposed match. It may belong to
// another NIC, so it is never sufficient to establish identity by itself.
function duid_mac(s) {
	let parts = match(lc(s), /^(00030001|00010001[0-9a-f]{8})([0-9a-f]{12})$/);
	if (!parts) return null;
	let pieces = [];
	for (let i = 0; i < 12; i += 2) push(pieces, substr(parts[2], i, 2));
	return mac(join(':', pieces));
}

// Exact format of mwctl/src/mlo.c connected_sta_mld_dump_callback().
// AP and APCLI dumps are intentionally not recognised as peer records.
export function parse_mld(dump) {
	let groups = [], group;
	for (let line in split(dump || '', '\n')) {
		line = trim(line);
		if (index(line, 'connected sta MLD dump start=') == 0) {
			group = { links: {} };
			continue;
		}
		if (!group) continue;
		if (index(line, 'Connectd STA MLD dump end<') == 0) {
			if (group.mac && length(group.links)) push(groups, group);
			group = null;
			continue;
		}
		let m = match(line, /^Connected sta mld macBSSID ([0-9A-Fa-f:]+)$/);
		if (m) group.mac = mac(m[1]);
		m = match(line, /^affiliated sta\[([0-9])\] (mac |BSSID |Link ID |bytes send=|bytes received=|signal strength=|last dl rate=|last ul rate=)([-0-9A-Fa-f:]+)$/);
		if (!m) continue;
		let l = group.links[m[1]] ||= {};
		switch (m[2]) {
		case 'mac ': l.mac = mac(m[3]); break;
		case 'BSSID ': l.bssid = mac(m[3]); break;
		case 'Link ID ': l.id = int(m[3]); break;
		case 'bytes send=': l.tx = int(m[3]); break;
		case 'bytes received=': l.rx = int(m[3]); break;
		case 'signal strength=': l.signal = int(m[3]); break;
		case 'last dl rate=': l.dl = int(m[3]); break;
		case 'last ul rate=': l.ul = int(m[3]); break;
		}
	}
	return groups;
}

function subnet(ip, ranges) {
	let a = iptoarr(ip);
	if (length(a) != 4) return false;
	for (let r in ranges) {
		let b = iptoarr(r.address), bits = int(r.mask);
		if (length(b) != 4 || !(bits > 0 && bits <= 32)) continue;
		for (let i = 0; bits > 0; i++, bits -= 8)
			if ((a[i] ^ b[i]) & (255 << (bits < 8 ? 8 - bits : 0))) break;
		if (bits <= 0) return true;
	}
	return false;
}

function signal(n) {
	if (n > 2147483647) n -= 4294967296;
	return n < 0 && n > -128 ? n : null;
}

function counted(rx, tx) {
	return type(rx) == 'int' && type(tx) == 'int' && rx >= 0 && tx >= 0;
}

function valid_ia(ia, item) {
	return (ia.valid == -1 || ia.valid > 0) && item['valid-lifetime'] != 0 && 'bound' in (ia.flags || []);
}

export function inventory(s, previous) {
	let rows = {}, nets = s.nets, lan = s.lan;
	let stations = {}, owner = {}, conflicts = {}, mlds = {}, live = {}, domains = {};
	let counters = {}, bss = {}, groups = parse_mld(s.mld);

	for (let ap in s.aps) {
		if (!nets[ap.dev]) continue;
		if (mac(ap.bssid)) bss[mac(ap.bssid)] = ap;
		for (let sta in ap.stations) {
			let m = mac(sta.mac);
			if (!m) continue;
			stations[ap.ifname + '/' + m] = sta;
		}
	}
	// Require a BSSID or an exact association on a known, in-scope AP.
	for (let group in groups) {
		for (let idx, l in group.links) {
			if (!l.mac || !l.bssid) continue;
			let ap = bss[l.bssid];
			if (!ap) {
				let hits = filter(s.aps, a => !mac(a.bssid) && !!stations[a.ifname + '/' + l.mac]);
				if (length(hits) == 1) ap = hits[0];
			}
			if (!ap || !nets[ap.dev]) continue;
			l.ap = ap;
			let key = ap.dev + '/' + l.mac, parent = ap.dev + '/' + group.mac;
			if ((owner[key] && owner[key] != group.mac) || (owner[parent] && owner[parent] != group.mac)) {
				conflicts[key] = conflicts[parent] = true;
				if (owner[key]) conflicts[ap.dev + '/' + owner[key]] = true;
				continue;
			}
			owner[parent] = owner[key] = group.mac;
			mlds[parent] = true;
		}
	}
	function row(dev, m, suffix, saved) {
		let key = dev + '/' + m, parent = owner[key];
		let ambiguous = conflicts[key] || conflicts[dev + '/' + parent];
		// If a formerly independent MAC is now an affiliated station,
		// keep its own policy visible and removable, never migrate it.
		if (saved && parent && parent != m) ambiguous = true;
		if (parent && !ambiguous) m = parent;
		let id = dev + '/' + m + (suffix || '');
		if (rows[id]) return rows[id];
		let r = rows[id] = {
			id, dev, network: nets[dev]?.name || dev, mac: m, name: '', addresses: [], links: [],
			ports: [], evidence: [], state: 'unknown', mld: !!(mlds[id] && !ambiguous),
			ambiguous: !!ambiguous, routed: false
		};
		if (m) {
			let d = domains[m] ||= {};
			d[dev] = true;
		}
		return r;
	}
	function observe(r, src, age, status) {
		if (!(src in r.evidence)) push(r.evidence, src);
		if (age != null && age >= 0 && (r.age == null || age < r.age)) r.age = age;
		if (status == 'online' || (r.state != 'online' && status == 'stale')) r.state = status;
	}
	function add(r, ip, src, state, extra) {
		if (!ip) return;
		push(r.addresses, { ip, src, state, ...(extra || {}) });
		observe(r, src);
	}
	function layer2(r, m) {
		if (m == r.mac) r.routed = true;
		else r.link_seen = true;
	}
	function attach(ap, m, l) {
		let r = row(ap.dev, m), k = ap.ifname + '/' + m;
		let sta = stations[k], key = r.id + '/' + k;
		if (counters[key]) return;
		// Never splice one counter from the SDK and the other from iwinfo.
		let sdk = counted(l?.rx, l?.tx);
		let link = {
			key, mac: m, id: l?.id, ifname: ap.ifname, band: ap.band, channel: ap.channel, mode: ap.mode,
			source: l ? 'MLD' : 'iwinfo', authorized: sta?.authorized, signal: signal(sta?.signal) || signal(l?.signal),
			txrate: sta?.tx?.rate || null, rxrate: sta?.rx?.rate || null,
			tx: sdk ? l.tx : sta?.tx?.bytes, rx: sdk ? l.rx : sta?.rx?.bytes,
			inactive: sta?.inactive
		};
		let source = (sdk ? 'MLD/' + l.id : 'iwinfo') + '/' + ap.bssid;
		let older = previous?.[key];
		if (older?.source == source && counted(older.rx, older.tx) && counted(link.rx, link.tx) &&
		    link.rx >= older.rx && link.tx >= older.tx)
			link.delta = link.rx - older.rx + link.tx - older.tx;
		counters[key] = { source, rx: link.rx, tx: link.tx };
		push(r.links, link);
		observe(r, link.source, 0, 'online');
	}
	for (let group in groups)
		for (let idx, l in group.links)
			if (l.ap && !conflicts[l.ap.dev + '/' + group.mac] && !conflicts[l.ap.dev + '/' + l.mac])
				attach(l.ap, l.mac, l);
	for (let ap in s.aps)
		for (let sta in ap.stations) {
			let m = mac(sta.mac);
			if (!m || !nets[ap.dev]) continue;
			// Some cfg80211 builds report the parent instead of the link address.
			let r = row(ap.dev, m);
			if (m == r.mac && r.mld && length(filter(r.links, l => l.ifname == ap.ifname))) continue;
			attach(ap, m);
		}

	for (let e in s.fdb) {
		let m = mac(e.mac), dev = e.master;
		if (!m || !e.ifname || e.dst || (e.state && !(e.state in [ 'stale', 'dynamic', 'reachable' ])) ||
		    'self' in (e.flags || [])) continue;
		if (e.vlan && nets[dev + '.' + e.vlan]) dev += '.' + e.vlan;
		if (!nets[dev]) continue;
		let r = row(dev, m);
		if (e.vlan && !match(dev, /\.[0-9]+$/)) {
			r.vlans ||= {};
			r.vlans[e.vlan] = true;
			if (length(r.vlans) > 1 || nets[dev].filtered) r.ambiguous = true;
		}
		let port = e.ifname + (e.vlan ? ' · VLAN ' + e.vlan : '');
		if (!(port in r.ports)) push(r.ports, port);
		let fresh = e.updated != null && e.updated >= 0 && e.updated <= 30 && e.state != 'stale';
		if (fresh) layer2(r, m);
		observe(r, 'FDB', e.updated, fresh ? 'online' : 'stale');
	}
	for (let n in s.neigh) {
		let m = mac(n.lladdr), ip = address(n.dst), state = words(n.state)[0];
		if (!nets[n.dev] || !m || !ip || !(state in [ 'REACHABLE', 'STALE', 'DELAY', 'PROBE', 'PERMANENT' ])) continue;
		let r = row(n.dev, m), src = index(ip, ':') >= 0 ? 'NDP' : 'ARP';
		let fresh = state == 'REACHABLE', fixed = state == 'PERMANENT';
		if (fresh) {
			let key = n.dev + '/' + ip;
			if (live[key] && live[key] != r.id) {
				r.ambiguous = true;
				if (rows[live[key]]) rows[live[key]].ambiguous = true;
				live[key] = 'conflict';
			} else live[key] = r.id;
			layer2(r, m);
		}
		add(r, ip, src, state, { age: fixed ? null : n.confirmed });
		observe(r, src, fixed ? null : n.confirmed, fresh ? 'online' : (fixed ? 'unknown' : 'stale'));
	}
	// Non-LAN prefixes disprove uniqueness even when their clients aren't
	// enumerated. A MAC or hostname is never a substitute for an IP scope.
	let networks = s.networks || {};
	if (!s.networks)
		for (let d, net in nets) networks[net.name] = { dev: d, ranges: net.ranges };
	function scoped(ip, m, origin) {
		let hits = filter(keys(networks), n => {
			let net = networks[n];
			if (origin?.shared || !ip || !subnet(ip, net.ranges)) return false;
			if (length(origin?.allow) && !(n in origin.allow) && !(net.dev in origin.allow)) return false;
			if (length(origin?.pools) && !(n in origin.pools)) return false;
			return !(n in (origin?.deny || [])) && !(net.dev in (origin?.deny || []));
		});
		let d = length(hits) == 1 ? networks[hits[0]].dev : null;
		if (d && nets[d]?.name == hits[0]) return row(d, m);
		let r = row('config', m, '/' + (origin?.instance || '-') + '/' + (ip || '-'));
		r.ambiguous = true;
		r.network = '网段待确认';
		return r;
	}
	for (let line in s.leases) {
		let origin = type(line) == 'object' ? line : {};
		let parts = words(origin.line || line), m = mac(parts[1]), ip = address(parts[2]);
		if (!m || !ip || index(ip, ':') >= 0 || !match(parts[0], /^[0-9]+$/)) continue;
		let r = scoped(ip, m, origin), dev = r.dev, until = int(parts[0]);
		let reused = live[dev + '/' + ip] && live[dev + '/' + ip] != r.id;
		let expired = until > 0 && until <= s.now;
		if (!expired && !reused) r.name ||= label(parts[3]);
		else observe(r, 'DHCPv4', null, 'stale');
		add(r, ip, 'DHCPv4', reused ? 'reused' : expired ? 'expired' : 'leased', { until, instance: origin.instance });
	}
	for (let host in s.hosts) {
		if (host.enabled == '0') continue;
		for (let m in words(host.mac)) {
			m = mac(m);
			if (!m) continue;
			let ip = address(host.ip), r = scoped(ip, m, host.origin);
			let reused = live[r.dev + '/' + ip] && live[r.dev + '/' + ip] != r.id;
			if (!reused) r.name = label(host.name) || r.name;
			observe(r, 'UCI');
			add(r, ip, 'UCI', reused ? 'reused' : 'bound', { instance: host.origin?.instance });
		}
	}
	for (let dev, data in s.dhcp6) {
		if (!nets[dev]) continue;
		let claims = {};
		for (let ia in data.leases) {
			if (length(ia.duid) > 260 || !match(ia.duid || '', /^[0-9a-fA-F]{4,}$/) || ia.iaid == null) continue;
			for (let item in ia['ipv6-addr']) {
				let ip = address(item.address);
				if (!ip || !valid_ia(ia, item)) continue;
				let claim = lc(ia.duid) + '/' + ia.iaid;
				claims[ip] = claims[ip] && claims[ip] != claim ? 'conflict' : claim;
			}
		}
		for (let ia in data.leases) {
			if (length(ia.duid) > 260 || !match(ia.duid || '', /^[0-9a-fA-F]{4,}$/) || ia.iaid == null) continue;
			let unlinked, hint = duid_mac(ia.duid);
			for (let item in ia['ipv6-addr']) {
				let ip = address(item.address);
				if (!ip || index(ip, ':') < 0) continue;
				let valid = valid_ia(ia, item);
				let id = valid && live[dev + '/' + ip];
				let mismatch = claims[ip] == 'conflict' || id == 'conflict' ||
					(id && hint && rows[id].mac != hint && !length(filter(rows[id].links, link => link.mac == hint)));
				if (mismatch && rows[id]) rows[id].ambiguous = true;
				if (mismatch) id = null;
				// Neither DUID-LL nor a reused DUID is proof of the current L2 sender.
				if (!id && !unlinked)
					unlinked = row(dev, null, '/' + ia.duid + '/' + ia.iaid + '/' + ip);
				let r = id ? rows[id] : unlinked;
				if (mismatch) r.ambiguous = true;
				if (valid && !mismatch) r.name ||= label(ia.hostname);
				add(r, ip, 'DHCPv6', mismatch ? 'mismatch' : valid ? 'leased' : 'expired',
				    { duid: ia.duid, iaid: ia.iaid, valid: ia.valid, lifetime: item['valid-lifetime'] });
			}
		}
	}
	for (let m in s.saved)
		if (lan && mac(m)) row(lan, mac(m), null, true);
	for (let id, r in rows) {
		if (length(domains[r.mac]) > 1 || r.link_seen) r.ambiguous = true;
		r.can_target = !!(r.mac && lan && r.dev == lan && r.routed && !r.ambiguous && r.state == 'online');
	}
	return { devices: values(rows), counters };
}
