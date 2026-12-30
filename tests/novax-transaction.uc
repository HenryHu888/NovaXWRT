// Fake filesystem and reload boundary for the production transaction.
// No commands, sockets or UCI writes. Injected by check-novax-devices.py.
let systemFile = '/etc/config/passwall', work = '/var/run/novax-devices-job';
let originalConfig = 'original configuration\n' + join('', map([1,2,3,4,5,6,7,8,9,10], () => '01234567890123456789012345678901234567890123456789'));
let mem = {}, scenario, reloads, stops, syncs;
let target = '02:00:00:00:01:01';
let ref = 'nxdev_020000000101';
let peer = '02:00:00:00:01:02';
let manual = '02:00:00:00:01:03';
function section(m) { return 'nxdev_' + replace(m, /:/g, ''); }
function fakeRead(path) {
	if (path == '/proc/net/tcp' || path == '/proc/net/udp') {
		let udp = path == '/proc/net/udp', table = '';
		for (let port in [ '0411', '2BC1', '042E', '14D7', '0035' ]) {
			if (reloads == 1 && udp && ((scenario == 'udp-node' && port == '2BC1') ||
				(scenario == 'udp-global' && port == '0411'))) continue;
			table += '  0: 00000000:' + port + ' 00000000:0000 ' + (udp ? '07' : '0A') + '\n';
		}
		return table;
	}
	if (path == '/var/run/v6dns-policy.state')
		return 'ok (fixture, passwall_socks=1) ' + (scenario == 'dns-stale' && syncs == 1 ? 0 : syncs);
	if (path == '/usr/share/passwall/app.sh' || path == '/usr/share/passwall/nftables.sh') return 'devices_v1';
	return mem[path];
}
function fakeWrite(path, value, limit) {
	if (path == '/sys/kernel/debug/hnat/hnat_entry') {
		assert(value == '8 ' + target || value == '9 10.0.0.11', 'PPE cleanup scope');
		if (scenario == 'ppe-fail' && reloads == 1) return 0;
	}
	mem[path] = limit ? substr(value, 0, limit) : value;
	return length(mem[path]);
}
function fakeAccess(path) { return path == '/usr/sbin/v6dns-policy-apply' || path == '/sys/kernel/debug/hnat/hnat_entry'; }
function fakeRename(path, dest) { mem[dest] = mem[path]; delete mem[path]; return true; }
function fakeUnlink(path) { delete mem[path]; }
function fakeMkdir(path, mode) { return true; }
function fakeSystem(cmd) {
	if (type(cmd) == 'array') {
		assert(join(' ', cmd) == '/usr/sbin/xwrt-ipv6 reroute ' + target ||
			join(' ', cmd) == '/usr/sbin/xwrt6ctl revoke out4 10.0.0.11', 'only the target');
		if (scenario == 'ct-fail' && reloads == 1) return 1;
		return 0;
	}
	if (index(cmd, 'app.sh stop') >= 0 && ++stops == 1 && scenario == 'stop-fail') return 1;
	if (index(cmd, 'app.sh start') >= 0) {
		reloads++;
		if (scenario == 'start-fail' && stops == 1) return 1;
		if (scenario == 'concurrent') mem[systemFile] = 'unrelated changes';
	}
	if (index(cmd, 'v6dns-policy-apply sync') >= 0 && ++syncs == 1 && scenario == 'dns-fail') return 1;
	return 0;
}
function fakeSleep(ms) {}
function fakeCursor() {
	return { changes: () => (scenario == 'dirty' ? { passwall: [1] } : {}),
		get: cfg => cfg == 'passwall' ? 'main' : null, load: () => true };
}
function fakePlan() { return ''; }
function fakeStage() { mem[work + '/passwall'] = originalConfig + 'applied\n'; }
function fakeReadPolicy() {
	let ours = {};
	ours[peer] = 'direct';
	let external = {};
	external[manual] = true;
	return { global: 'main', acl: true, ours, external, nodes: { route: {} }, routes: {}, config: { node_socks_port: '1070' },
		running: { ACL_GLOBAL_node: 'main', ACL_GLOBAL_redir_port: '1041', USE_TABLES: 'nftables' } };
}
function fakeCollect() { return { lan: 'br-lan', devices: [ { id: 'target', mac: target, addresses: [ { src: 'ARP', ip: '10.0.0.11' }, { src: 'DHCP', ip: '10.0.0.99' } ] } ] }; }
function fakeRunning() {
	return { ACL_GLOBAL_node: 'main', USE_TABLES: 'nftables', ACL_GLOBAL_redir_port: '1041',
		ACL_nxdev_020000000101_node: 'route', ACL_nxdev_020000000101_redir_port: '11201' };
}
function fakePopen(cmd) {
	let rules = 'chain PSW_MANGLE {\n';
	let ipv6 = index(cmd, 'PSW_MANGLE_V6') >= 0;
	if (index(cmd, 'PSW_DNS') >= 0 || (ipv6 && scenario == 'no-v6' && reloads == 1))
		return { read: () => 'chain empty {}', close: () => 0 };
	for (let proto in [ 'tcp', 'udp' ]) {
		if (reloads == 1 && (scenario == 'global' || scenario == 'global-' + proto)) continue;
		if (reloads > 0 && scenario == 'restore-fail') continue;
		rules += 'ip protocol ' + proto + ' counter packets 4 bytes 120 meta mark 0x50005731 tproxy ip to :1041 comment "默认"\n';
	}
	if (scenario != 'manual' || reloads != 1)
		rules += 'ip protocol tcp ether saddr ' + manual + ' counter packets ' + reloads + ' bytes 80 return comment "Lab"\n';
	if (scenario != 'failure' && scenario != 'concurrent' && stops == 1 && reloads == 1) {
		for (let proto in [ 'tcp', 'udp' ]) {
			rules += 'ip protocol ' + proto + ' iifname "br-lan" ether saddr ' + target +
				' counter packets 0 bytes 0 meta mark 0x50005731 tproxy ip to :11201 comment "' + ref + '"\n';
		}
	}
	if (scenario != 'missing-peer' || reloads != 1)
		for (let proto in [ 'tcp', 'udp' ])
			rules += 'ip protocol ' + proto + ' iifname "br-lan" ether saddr ' + peer +
				' counter packets 0 bytes 0 return comment "' + section(peer) + '"\n';
	if (ipv6) rules = replace(replace(rules, /ip protocol/g, 'meta l4proto'), /tproxy ip /g, 'tproxy ip6 ');
	return { read: () => rules, close: () => 0 };
}
