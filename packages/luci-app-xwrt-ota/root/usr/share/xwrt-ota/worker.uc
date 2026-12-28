'use strict';

import { access, popen, readfile, rename, stat, statvfs, unlink, writefile } from 'fs';
import { connect } from 'ubus';

// worker.sh holds the job lock, sets umask 077 and enters this private tmpfs directory.
const app = '/usr/share/xwrt-ota/';
const image = '/var/run/xwrt-ota/firmware.bin';
const base = 'https://github.com/HenryHu888/XWRT/releases/';
const action = ARGV[0];

function save(dest, data) {
	let tmp = dest + '.new';
	if (writefile(tmp, data) !== length(data) || !rename(tmp, dest))
		exit(1);
}

function fail(reason) {
	save('phase', reason);
	exit(1);
}

function read_json(file, limit, error) {
	let raw = readfile(file, limit + 1);
	if (!raw || length(raw) > limit) fail(error);
	try { return json(raw); }
	catch (e) { fail(error); }
}

function fetch(path, output, size, timeout) {
	if (system([ 'curl', '-q', '-fsSL', '--proto', '=https', '--proto-redir', '=https',
		'--max-redirs', '5', '--connect-timeout', '12', '--max-time', timeout,
		'--speed-limit', '1024', '--speed-time', '30', '--max-filesize', size,
		'-o', output, base + path ]) !== 0) fail('network');
}

function digest(firmware) {
	let proc = popen(firmware ? 'sha256sum firmware.bin' : 'sha256sum ota.json');
	let sum = proc?.read('line');
	if (!proc || proc.close() !== 0 || !match(sum || '', /^[0-9a-f]{64} /))
		fail('checksum');
	return substr(sum, 0, 64);
}

// Calendar date followed by a six-digit revision. r10 must sort after r9.
function version(tag) {
	let m = type(tag) == 'string' && match(tag, /^v([0-9]{4})\.([0-9]{2})\.([0-9]{2})-r([1-9][0-9]{0,5})$/);
	if (!m || length(m[0]) != length(tag)) fail('invalid');
	let year = int(m[1], 10), month = int(m[2], 10), day = int(m[3], 10);
	let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
	let days = [ 0, 31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 ];
	if (!year || month < 1 || month > 12 || day < 1 || day > days[month]) fail('invalid');
	return (year * 10000 + month * 100 + day) * 1000000 + int(m[4], 10);
}

function call_system(method, args) {
	let ub = connect(null, 30);
	let response = ub?.call('system', method, args);
	if (ub) ub.disconnect();
	return response;
}

function device() {
	let board = call_system('board', {});
	if (board?.release?.distribution !== 'XWRT' || board.rootfs_type !== 'squashfs')
		fail('unsupported');
	if (board.release.target === 'mediatek/filogic' && board.board_name === 'glinet,gl-mt3600be') {
		if (!match(readfile('/proc/mtd') || '', /(^|\n)mtd[0-9]+: 1d800000 [0-9a-f]+ "ubi"(\n|$)/))
			fail('layout');
		return { platform: 'mt3600be', name: 'xwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin' };
	}
	if (board.release.target === 'x86/64') {
		if (!access('/sys/firmware/efi')) fail('layout');
		return { platform: 'x86_64', name: 'xwrt-x86-64-generic-squashfs-combined-efi.img.gz' };
	}
	fail('unsupported');
}

function select_image() {
	if (system([ 'usign', '-V', '-q', '-p', app + 'release.pub', '-m', 'ota.json', '-x', 'ota.json.sig' ]) !== 0)
		fail('signature');
	let id = digest(false);
	if (action != 'check' && id !== ARGV[1]) fail('invalid');
	let m = read_json('ota.json', 16384, 'invalid');
	if (m?.schema !== 1 || type(m.images) != 'object' ||
	    type(m.revision) != 'string' || !match(m.revision, /^[0-9a-f]{40}$/) ||
	    type(m.notes) != 'string' || length(m.notes) > 4096) fail('invalid');
	let current = version(trim(readfile(app + 'tag') || ''));
	let latest = version(m.tag);
	let oldest = m.keep_from == null ? null : version(m.keep_from);
	if (oldest != null && oldest >= latest) fail('invalid');

	let target = device(), entry = m.images[target.platform];
	if (entry == null) fail('unsupported');
	if (entry.name !== target.name || type(entry.size) != 'int' || entry.size < 1 ||
	    entry.size > 268435456 || type(entry.sha256) != 'string' ||
	    !match(entry.sha256, /^[0-9a-f]{64}$/)) fail('invalid');

	let release = {
		id, tag: m.tag, revision: m.revision, notes: m.notes, name: target.name,
		size: entry.size, sha256: entry.sha256, platform: target.platform,
		newer: latest > current, compatible: oldest != null && current >= oldest
	};
	save('selected.json', sprintf('%J', release));
	if (!release.newer) {
		save('phase', 'current');
		exit(0);
	}
	return release;
}

function preflight(release) {
	if (stat(image)?.size !== release.size || digest(true) !== release.sha256) fail('checksum');
	if (release.platform == 'x86_64') {
		if (system([ '/bin/sh', app + 'check-gpt.sh' ]) !== 0) fail('layout');
	}
	else {
		if (system([ 'fwtool', '-q', '-i', 'image.meta', image ]) !== 0) fail('incompatible');
		let meta = read_json('image.meta', 32768, 'incompatible');
		let boards = meta?.new_supported_devices ?? meta?.supported_devices;
		if (meta?.version?.dist !== 'XWRT' || meta.version.target !== 'mediatek/filogic' ||
		    type(boards) != 'array' || !('glinet,gl-mt3600be' in boards)) fail('incompatible');
	}

	let result = call_system('validate_firmware_image', { path: image });
	if (result?.valid !== true) fail('incompatible');
	unlink('can_keep');
	let keep = action != 'reset' && release.compatible && result.allow_backup === true &&
		system([ '/sbin/sysupgrade', '-T', image ]) === 0;
	if (action == 'keep' && !keep) fail('incompatible');
	if (keep) save('can_keep', '1');
	else if (system([ '/sbin/sysupgrade', '-T', '-n', image ]) !== 0) fail('incompatible');
}

if (action == 'check') {
	fetch('latest/download/ota.json', 'ota.json', 16384, 30);
	fetch('latest/download/ota.json.sig', 'ota.json.sig', 2048, 30);
}

// Revalidate the same signed manifest, image and device after confirmation.
let release = select_image();
if (action == 'check') {
	save('phase', 'available');
}
else if (action == 'download') {
	if ((statvfs('.')?.freesize || 0) < release.size + 16777216) fail('storage');
	fetch('download/' + release.tag + '/' + release.name, image, release.size, 900);
	save('phase', 'verifying');
	preflight(release);
	save('phase', 'ready');
}
else if (action == 'keep' || action == 'reset') {
	preflight(release);
	let reset = action == 'reset';
	save('phase', reset ? 'resetting' : 'flashing');
	if (system(reset ? [ '/sbin/sysupgrade', '-n', image ] : [ '/sbin/sysupgrade', image ]) !== 0)
		fail('install_failed');
}
