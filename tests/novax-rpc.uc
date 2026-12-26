// Deterministic I/O for the real RPC methods. No system or ubus calls.
let fakeNow = 1800000001, tasks = [], commands = [], sent = [], saved = '';
let sampleMac = '02:00:00:00:01:01', api;
function fakeTime() { return fakeNow; }
function task(fn, reply) {
	push(tasks, () => reply(fn()));
	return { finished: () => false };
}
function cursor() {
	return {
		get_all: () => null, load: () => true, changes: () => ({}), commit: () => true,
		get: (cfg, id, key) => cfg != 'novax_devices' ? null : (key ? saved : !!saved),
		set: (cfg, id, key, value) => { if (key == 'alias') saved = value; return true; },
		delete: () => { saved = ''; return true; },
		foreach: (cfg, kind, cb) => {
			if (kind == 'wifi-iface') cb({ mode: 'ap', mlo: '1' });
			if (kind == 'dnsmasq') cb({ leasefile: '/tmp/dhcp.leases' });
			if (kind == 'zone') cb({ name: 'lan', network: [ 'lan' ] });
		}
	};
}
function readfile(path, limit) {
	if (path == '/tmp/dhcp.leases') return '1800000100 02:00:00:00:01:02 192.0.2.42 <script> *\n';
	return '';
}
function writefile(path, value) { die('unexpected write'); }
function access(path) { return path == '/usr/sbin/mwctl'; }
function readlink(path) { return ''; }
function unlink(path) { die('unexpected delete'); }
function mkdir(path) { die('unexpected mkdir'); }
function rmdir(path) { die('unexpected rmdir'); }
function fakeSystem(cmd) { die('unexpected command'); }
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
			case 'assoclist': return { results: [ { mac: sampleMac, signal: -64 } ] };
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
		data = '[{"dev":"br-lan","dst":"192.0.2.17","lladdr":"02:00:00:00:01:01","confirmed":1,"state":["REACHABLE"]}]';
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
	assert(api.rename.call({ args }).ok && saved == 'Lab', 'save alias');
	assert(api.list.call(req) == 'deferred', 'invalidate after write');
	shift(tasks)();
	assert(sent[1].devices[0].alias == 'Lab', 'reload alias');
	assert(api.rename.call({ args }).error == 'changed', 'concurrent alias change');
	args.before = 'Lab';
	args.value = '';
	assert(api.rename.call({ args }).ok && !saved, 'revoke alias');
	api.list.call(req);
	shift(tasks)();
	assert(api.policy.call({ args: { ...args, before: 'inherit', choice: 'direct' } }).error == 'absent', 'no proxy writes');
	fakeNow += 13;
	assert(api.list.call(req) == 'deferred' && length(tasks) == 1, 'cache expiry');
	print('PASS rpcd list, passive calls, cached reads, deferred concurrency, reversible alias and no proxy\n');
}
