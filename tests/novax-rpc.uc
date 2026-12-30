// Deterministic I/O for the real RPC methods. No system or ubus calls.
let fakeNow = 1800000001, tasks = [], commands = [], sent = [], clients = {}, offline = false, syncs = 0;
let sampleMac = '02:00:00:00:01:01', api;
function fakeTime() { return fakeNow; }
function task(fn, reply) {
	push(tasks, () => reply(fn()));
	return { finished: () => false };
}
function cursor() {
	return {
		get_all: (cfg, id) => cfg == 'novax_devices' ? clients[id] : null, load: () => true, changes: () => ({}), commit: () => true,
		get: (cfg, id, key) => cfg == 'novax_devices' ? clients[id]?.[key || '.type'] : null,
		set: (cfg, id, key, value) => {
			assert(cfg == 'novax_devices', 'only local device writes');
			if (value == null) clients[id] = { '.name': id, '.type': key };
			else clients[id][key] = value;
			return true;
		},
		delete: (cfg, id, key) => {
			if (key) delete clients[id][key]; else delete clients[id];
			return true;
		},
		foreach: (cfg, kind, cb) => {
			if (kind == 'device') for (let k, v in clients) cb(v);
			if (kind == 'wifi-iface') cb({ mode: 'ap', mlo: '1' });
			if (kind == 'dnsmasq') cb({ leasefile: '/tmp/dhcp.leases' });
			if (kind == 'zone') cb({ name: 'lan', network: [ 'lan' ] });
		}
	};
}
function readfile(path, limit) {
	if (path == '/tmp/dhcp.leases') return '1800000100 02:00:00:00:01:02 192.0.2.42 <script> *\n';
	if (path == '/var/run/xwrt-ipv6.json' && !offline)
		return '{"ra":true,"prefix":"2001:db8::/64","devices":{"02:00:00:00:01:01":{"addresses":["2001:db8::1"]}}}';
	return '';
}
function writefile(path, value) { die('unexpected write'); }
function access(path) { return path == '/usr/sbin/mwctl'; }
function readlink(path) { return ''; }
function unlink(path) { die('unexpected delete'); }
function mkdir(path) { die('unexpected mkdir'); }
function rmdir(path) { die('unexpected rmdir'); }
function fakeSystem(cmd) {
	assert(cmd == '/usr/sbin/xwrt-ipv6 sync >/dev/null 2>&1', 'IPv6 sync only');
	syncs++;
	return 0;
}
function connect(path, timeout) {
	assert(timeout == 1, 'ubus timeout');
	return {
		call: (obj, method, params) => {
			switch (method) {
			case 'dump':
				return { interface: [ { interface: 'lan', l3_device: 'br-lan',
					'ipv4-address': [ { address: '192.0.2.1', mask: 24 } ] } ] };
			case 'status':
				return { radio0: { interfaces: [
					{ ifname: 'ra0', config: { mode: 'ap', network: [ 'lan' ] } },
					{ ifname: 'ra0;bad', config: { mode: 'ap', network: 'lan' } },
					{ ifname: 'apcli0', config: { mode: 'sta', network: 'wan' } }
				] } };
			case 'info':
				assert(params.device == 'ra0', 'downstream AP only');
				return { mode: 'Master', channel: 6, frequency: 2437, bssid: '02:00:00:00:20:01' };
			case 'assoclist': return { results: offline ? [] : [ { mac: sampleMac, signal: -64 } ] };
			case 'devices': return { devices: [ 'ra0' ] };
			case 'ipv6leases': return { device: {} };
			}
			die('unexpected API');
		},
		disconnect: () => true
	};
}
function popen(cmd) {
	push(commands, cmd);
	let data;
	switch (cmd) {
	case 'timeout 2 ip -j -s neigh show 2>/dev/null':
		data = offline ? '[]' : '[{"dev":"br-lan","dst":"192.0.2.17","lladdr":"02:00:00:00:01:01","confirmed":1,"state":["REACHABLE"]}]';
		break;
	case 'timeout 2 bridge -j -s fdb show 2>/dev/null': data = '[]'; break;
	case 'timeout 2 /usr/sbin/mwctl dev ra0 dump con_sta_mld all 2>/dev/null': data = 'no connected sta mld get from driver'; break;
	default: die('unexpected command');
	}
	return { read: limit => data, close: () => 0 };
}
function runChecks() {
	let req = { defer: () => 'deferred', reply: r => push(sent, r) };
	assert(api.list.call(req) == 'deferred' && api.list.call(req).error == 'busy', 'defer and bound requests');
	shift(tasks)();
	let data = sent[0];
	assert(data.ok && length(data.devices) == 2 && !length(data.errors), 'live list shape');
	let client = data.devices[0];
	assert(client.mac == sampleMac && client.links[0].band == '2g' && client.addresses[0].ip == '192.0.2.17', 'association and IPv4');
	assert(data.proxy.issue == 'absent' && !data.counters && length(commands) == 3, 'passive reads, no plugin');
	assert(api.list.call(req).ok && !length(tasks), 'cache');
	let args = { id: client.id, mac: client.mac, before: '', value: '<script>' };
	assert(api.rename.call({ args }).error == 'name', 'malformed alias');
	args.value = 'Lab';
	let key = 'nxdev_020000000101';
	assert(api.rename.call({ args }).ok && clients[key].alias == 'Lab', 'save alias');
	assert(api.list.call(req) == 'deferred', 'invalidate after write');
	shift(tasks)();
	assert(sent[1].devices[0].alias == 'Lab', 'reload alias');
	assert(api.rename.call({ args }).error == 'changed', 'concurrent alias change');
	assert(api.policy.call({ args: { ...args, before: 'inherit', choice: 'direct' } }).error == 'absent', 'no proxy writes');
	assert(!client.ipv6.enabled && !length(client.ipv6.ports) && !length(client.ipv6.addresses), 'IPv6 off by default');
	let change6 = { id: client.id, mac: client.mac, before: client.ipv6.before, enabled: true, ports: [] };
	for (let invalid in [ [ 'udp:0' ], [ 'tcp:65536' ], [ 'tcp:80', 'both:80' ], [ 'bad:1' ], [ 'udp:1\n' ] ])
		assert(api.ipv6.call({ args: { ...change6, ports: invalid } }).error == 'port', 'invalid ports');
	change6.ports = [ 'both:1234', 'udp:65535' ];
	assert(api.ipv6.call({ ...req, args: change6 }) == 'deferred', 'async IPv6 grant without proxy');
	assert(api.rename.call({ args }).error == 'busy', 'serialize alias');
	shift(tasks)();
	assert(sent[-1].ok && clients[key].public6 == '1' && clients[key].alias == 'Lab' && clients[key].inbound6[0] == 'both:1234', 'saved grant');
	api.list.call(req);
	shift(tasks)();
	let v = sent[-1].devices[0].ipv6;
	assert(v.enabled && v.addresses[0] == '2001:db8::1', 'bound address');
	assert(api.ipv6.call({ ...req, args: change6 }).error == 'changed', 'stale IPv6 write');
	assert(!v.dual && v.before == '1/both:1234,udp:65535', 'legacy scope and write token');
	change6.before = v.before;
	assert(api.ipv6.call({ ...req, args: { ...change6, dual: '1' } }).error == 'identity', 'boolean scope only');
	assert(api.ipv6.call({ ...req, args: { ...change6, dual: true } }) == 'deferred', 'explicit dual stack');
	shift(tasks)();
	assert(sent[-1].ok && clients[key].outbound6 == 'dual', 'saved outbound');
	api.list.call(req);
	shift(tasks)();
	v = sent[-1].devices[0].ipv6;
	assert(v.dual && v.before == 'dual/both:1234,udp:65535', 'scope in compare token');
	assert(api.ipv6.call({ ...req, args: change6 }).error == 'changed', 'stale scope');
	assert(!v.native, 'upgrade must keep native routing off');
	change6.before = v.before;
	assert(api.ipv6.call({ ...req, args: { ...change6, dual: true, native: true } }) == 'deferred', 'native opt in');
	shift(tasks)();
	assert(sent[-1].ok && clients[key].native6 == '1', 'saved native route');
	api.list.call(req);
	shift(tasks)();
	v = sent[-1].devices[0].ipv6;
	assert(v.native && v.dual && v.before == 'native/dual/both:1234,udp:65535', 'native compare token');
	assert(api.ipv6.call({ ...req, args: change6 }).error == 'changed', 'stale native');
	args.before = 'Lab';
	args.value = '';
	assert(api.rename.call({ args }).ok && !clients[key].alias && clients[key].public6 == '1', 'remove alias only');
	offline = true;
	api.list.call(req);
	shift(tasks)();
	let gone = filter(sent[-1].devices, d => d.mac == sampleMac)[0];
	assert(gone.ipv6.enabled && !gone.can_target && !length(gone.ipv6.addresses), 'offline grant remains visible');
	change6.before = v.before;
	change6.ports = [ 'tcp:123' ];
	assert(api.ipv6.call({ ...req, args: change6 }).error == 'identity', 'no new offline ports');
	change6.ports = [ 'tcp:1234' ];
	assert(api.ipv6.call({ ...req, args: change6 }) == 'deferred', 'offline protocol restriction');
	shift(tasks)();
	assert(sent[-1].ok && syncs == 4 && !clients[key].native6 && !clients[key].outbound6 && join(',', clients[key].inbound6) == 'tcp:1234', 'sync before success');
	api.list.call(req);
	shift(tasks)();
	change6.before = filter(sent[-1].devices, d => d.mac == sampleMac)[0].ipv6.before;
	assert(api.ipv6.call({ ...req, args: { ...change6, dual: true } }).error == 'identity', 'no offline expansion');
	assert(api.ipv6.call({ ...req, args: { ...change6, native: true } }).error == 'identity', 'no offline native');
	assert(api.ipv6.call({ ...req, args: { ...change6, enabled: false, ports: [] } }) == 'deferred', 'offline revoke');
	shift(tasks)();
	assert(sent[-1].ok && !clients[key] && syncs == 5, 'clear device and ports');
	api.list.call(req);
	shift(tasks)();
	fakeNow += 13;
	assert(api.list.call(req) == 'deferred' && length(tasks) == 1, 'cache expiry');
	print('PASS rpcd list, cache, concurrency, aliases independent of IPv6 grants, port validation, offline revoke, no proxy\n');
}
