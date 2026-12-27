// The wizard and PassWall worker share one private job directory. Never pass
// secrets to the shell or let a UCI commit consume someone else's deltas.
'use strict';

import { open, popen, readfile, rename, glob, unlink, access, stat, lstat } from 'fs';
import { cursor } from 'uci';

const job = '/var/run/novax-job';
const config = '/etc/config/';

function private_file(path, data) {
	let f = open(path, 'wx', 0600);
	if (!f) return false;
	let ok = f.write(data) === length(data) && f.flush();
	f.close();
	if (ok && readfile(path) === data) return true;
	unlink(path);
	return false;
}

function pending_files(name) {
	// rpcd has a separate save directory for each LuCI session.
	if (access('/var/run/uci/' + name) || stat('/tmp/.uci/' + name)?.size) return true;
	for (let file in glob('/var/run/rpcd/uci-*/' + name))
		if (stat(file)?.size) return true;
	return false;
}

function pending(name) {
	return pending_files(name) || !!length(cursor().changes(name));
}

function unchanged(name, expected) {
	let path = config + name;
	return !pending(name) && lstat(path)?.type == 'file' && readfile(path) === expected;
}

// Hold libuci's file lock across the final comparison and rename. Re-read
// the path as well, since a writer may already have replaced the inode.
function replace_config(name, expected, data) {
	let path = config + name, tmp = config + '.novax-setup-' + name;
	if (!private_file(tmp, data)) return 'storage';
	let rc = 'concurrent';
	if (unchanged(name, expected)) {
		let f = open(path, 'r');
		if (f?.lock('xn') && stat('/proc/self/fd/' + f.fileno())?.inode == lstat(path)?.inode &&
		    !pending_files(name) &&
		    readfile(path) === expected)
			rc = rename(tmp, path) ? null : 'storage';
		if (f) f.close();
	}
	if (rc) unlink(tmp);
	return rc;
}

// Called by subscribe.lua while it holds the subscription lock and
// novax-setup holds the service lock. Never re-enter /etc/init.d/passwall.
const app = 'NOVAX_SETUP=1 /usr/share/passwall/app.sh ';
function running() {
	let v = {};
	for (let line in split(readfile('/tmp/etc/passwall/var') || '', '\n')) {
		let m = match(line, /^(ENABLED_ACLS|ENABLED_DEFAULT_ACL|USE_TABLES|ACL_GLOBAL_node|ACL_GLOBAL_redir_port)=['"]?([a-zA-Z0-9_]+)['"]?$/);
		if (m) v[m[1]] = m[2];
	}
	return v;
}

function clean(data) {
	if (access('/var/run/novax-devices-job') || !unchanged('passwall', data)) return false;
	for (let name in [ 'dhcp', 'firewall', 'mosdns', 'v6dns_policy', 'network' ])
		if (pending(name)) return false;
	return true;
}

// A procd reload may briefly close dnsmasq's local socket. Retry only
// dig's "no reply" exit code. SERVFAIL and NODATA still fail.
function probe(name) {
	let cmd = 'answer=$(dig +short +tries=1 +time=3 @127.0.0.1 ' + name +
		' A) || exit $?; printf "%s\\n" "$answer" | grep -Eq "^([0-9]{1,3}[.]){3}[0-9]{1,3}$"';
	for (let i = 0; i < 3; i++) {
		let rc = system(cmd);
		if (rc === 0) return true;
		if (rc != 9 || i == 2) return false;
		sleep(500);
	}
}

function dns(active) {
	let prior = readfile('/var/run/v6dns-policy.state');
	if (system('/usr/sbin/v6dns-policy-apply sync') != 0) return false;
	let state = readfile('/var/run/v6dns-policy.state') || '';
	return prior !== state && index(state, 'ok ') == 0 && index(state, 'passwall_socks=' + active) >= 0 &&
		probe('connect.rom.miui.com');
}

function forwarding(v) {
	if (v.ACL_GLOBAL_node != 'novax_auto' || !match(v.ACL_GLOBAL_redir_port || '', /^[0-9]+$/)) return false;
	let f = popen('nft list chain inet passwall PSW_MANGLE');
	if (!f) return false;
	let rules = f.read('all') || '', seen = {};
	if (f.close() != 0) return false;
	for (let line in split(rules, '\n')) {
		let m = match(line, /ip protocol (tcp|udp) .*tproxy (ip )?to :([0-9]+) .*comment "默认"/);
		if (m && m[3] == v.ACL_GLOBAL_redir_port && !match(line, /saddr|iif/)) seen[m[1]] = true;
	}
	return seen.tcp && seen.udp;
}

function activate(data, port) {
	if (!clean(data) || system('PASSWALL_RESTART=1 ' + app + 'stop') ||
	    !clean(data) || system('/usr/sbin/v6dns-policy-apply sync') ||
	    !clean(data) || system(app + 'start')) return false;
	for (let i = 0; i < 5; i++) {
		if (!clean(data)) return false;
		if (forwarding(running()) && system("busybox pgrep -f 'sing-box run -c /tmp/etc/passwall/acl/default/global[.]json' >/dev/null") == 0 &&
		    system('test "$(curl -q -s --socks5-hostname 127.0.0.1:' + port +
		           ' --max-time 5 -w "%{http_code}" -o /dev/null https://connect.rom.miui.com/generate_204)" = 204') == 0)
			return clean(data) && dns(1) && probe('cp.cloudflare.com');
		sleep(1000);
	}
	return false;
}

function run(count) {
	let before = readfile(job + '/previous'), after = readfile(job + '/novax_import');
	if (!before || !after || !(count > 0) || !clean(before)) return 'concurrent';
	let old = cursor().get_all('passwall', '@global[0]'), v = running();
	// These settings make the upstream start/stop scripts commit PassWall.
	if (old?.enabled != '0' || old.dnsmasq_dns_redirect || old.dnsmasq_servers ||
	    old.flush_set == '1' || old.flush_set_on_reboot == '1' ||
	    cursor().get('dhcp', '@dnsmasq[0]', 'dns_redirect') == '1' ||
	    v.ENABLED_DEFAULT_ACL == '1' || v.ACL_GLOBAL_node) return 'profile';
	let c = cursor(job, job + '/delta', ''), name = 'novax_import';
	let port = c.get(name, '@global[0]', 'node_socks_port');
	let req = json(readfile(job + '/request'));
	if (!match(port || '', /^[0-9]{1,5}$/) || !c.get(name, 'sub_novax', 'md5') ||
	    c.get(name, 'sub_novax', 'url') !== req.url || c.get(name, 'sub_novax', 'remark') !== req.remark ||
	    c.get(name, '@global[0]', 'node') != 'novax_auto' || c.get(name, '@global[0]', 'enabled') != '1')
		return 'import_failed';
	let err = replace_config('passwall', before, after);
	if (err) return err;
	try {
		if (activate(after, port) && clean(after)) return 'enabled';
	} catch (e) {}
	// Revert only our own exact publication, and never apply pending edits.
	err = replace_config('passwall', after, before);
	if (err) return err == 'concurrent' ? err : 'restore_failed';
	if (!clean(before) || system(app + 'stop') || !clean(before)) return 'restore_failed';
	let acl = v.ENABLED_ACLS == '1';
	if (acl && (system(app + 'start') || running().ENABLED_ACLS != '1' ||
	    running().USE_TABLES != v.USE_TABLES)) return 'restore_failed';
	if (!clean(before) || !dns(0) || !clean(before)) return 'restore_failed';
	return acl ? 'acl_restored' : 'start_failed';
}

let count = int(ARGV[0]), result = 'restore_failed';
try { result = run(count); } catch (e) {}
assert(private_file(job + '/result', result + ' ' + (result == 'enabled' ? count : 0) + '\n'));
