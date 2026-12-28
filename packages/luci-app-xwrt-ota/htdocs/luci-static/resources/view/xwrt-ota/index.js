'use strict';
'require view';
'require rpc';
'require poll';
'require ui';

const method = (name, params = []) => rpc.declare({ object: 'luci.xwrt_ota', method: name, params, expect: {} });
const status = method('status'), check = method('check'), download = method('download', ['id']);
const discard = method('discard', ['id']), install = method('install', ['id', 'mode']);
const zh = /^zh/i.test(document.documentElement.lang || navigator.language);
const t = (cn, en) => zh ? cn : en;
const text = value => document.createTextNode(String(value || '—'));
const releases = 'https://github.com/HenryHu888/XWRT/releases';
const size = bytes => (bytes / 1048576).toFixed(2) + ' MiB';
const busy = {
	checking: t('正在检查正式发行版…', 'Checking for stable releases…'),
	downloading: t('正在下载固件…', 'Downloading firmware…'),
	verifying: t('正在校验固件和设备兼容性…', 'Checking integrity and compatibility…'),
	confirming: t('正在复核签名和固件…', 'Rechecking the signature and firmware…')
};
const errors = {
	interrupted: t('后台任务已中断，临时下载已清理。请重新检查更新。', 'The upgrade task stopped. Temporary files were cleared. Check again.'),
	network: t('下载失败，请检查网络、系统时间和发行版附件。', 'Download failed. Check connectivity, system time and release assets.'),
	signature: t('清单签名无效，请重新检查更新。', 'Invalid release signature. Check again.'),
	invalid: t('发行清单格式错误或已变更。', 'The release metadata is invalid or has changed.'),
	unsupported: t('该发行版没有适用于此设备的固件。', 'No compatible image is available for this device.'),
	layout: t('启动方式或分区布局不匹配，已停止升级。', 'Boot mode or partition layout mismatch. Upgrade blocked.'),
	checksum: t('固件大小或 SHA-256 不匹配，已删除下载文件。', 'Size or SHA-256 mismatch. Download removed.'),
	storage: t('临时存储空间不足或无法写入。', 'Temporary storage is full or unavailable.'),
	incompatible: t('固件未通过原生升级检查，请核对板型和配置兼容性。', 'Native upgrade check failed. Check the device and configuration compatibility.'),
	install_failed: t('系统未能启动升级。', 'The system could not start the upgrade.')
};

function row(label, content) {
	return E('div', { 'class': 'cbi-value' }, [
		E('div', { 'class': 'cbi-value-title' }, [ label ]),
		E('div', { 'class': 'cbi-value-field' }, [ typeof content === 'string' ? text(content) : content ])
	]);
}

function button(label, click, primary) {
	return E('button', { type: 'button', 'class': 'btn' + (primary ? ' cbi-button-action important' : ''), click }, [ label ]);
}

function confirmUpgrade(s, start) {
	const keep = E('input', { type: 'checkbox' }), erase = E('input', { type: 'checkbox' });
	const warning = E('p', { 'class': 'alert-message warning' }, [
		E('label', {}, [ erase, ' ', t('我确认清空所有设置，升级后需重新配置网络。', 'Erase all settings. I will need to configure the network again.') ])
	]);
	const submit = button(t('确认升级', 'Install upgrade'), () => {
		ui.hideModal();
		start(keep.checked ? 'keep' : 'reset');
	}, true);
	keep.checked = !!s.can_keep;
	function update() {
		warning.hidden = keep.checked;
		submit.disabled = !keep.checked && !erase.checked;
	}
	keep.onchange = erase.onchange = update;
	update();
	ui.showModal(t('安装固件', 'Install firmware'), [
		E('p', {}, [ text(s.model), ' · ', text(s.current), ' → ', text(s.release.tag) ]),
		E('p', {}, [ t('升级会中断网络并自动重启，请勿断电。', 'The network will go offline and the device will reboot. Keep the power connected.') ]),
		s.can_keep ? E('label', {}, [ keep, ' ', t('保留当前配置', 'Keep current settings') ]) :
			E('p', {}, [ t('此版本需要全新安装。', 'This upgrade requires a clean installation.') ]),
		warning,
		E('div', { 'class': 'right' }, [ button(_('Cancel'), ui.hideModal), ' ', submit ])
	]);
}

return view.extend({
	load() { return status(); },
	render(initial) {
		const body = E('div', { 'class': 'cbi-section', 'aria-live': 'polite' });
		const writable = L.hasViewPermission();
		let request = false, reconnect = null, pending = null, tracking = false;

		function track(active) {
			if (tracking === active) return;
			tracking = active;
			if (active) poll.add(refresh, 1);
			else poll.remove(refresh);
		}

		function flashing(reset) {
			if (reconnect) return;
			track(true);
			ui.showModal(t('正在升级', 'Installing firmware'), [
				E('p', { 'class': 'spinning' }, [ t('请勿断电。重启后页面将自动重新连接。', 'Keep power connected. This page will reconnect after reboot.') ]),
				reset ? E('p', {}, [ t('请用网线连接 LAN，重新获取地址后访问 https://10.0.0.1。', 'Connect to a LAN port, renew your address, then open https://10.0.0.1.') ]) : ''
			]);
			reconnect = window.setTimeout(() => {
				track(false);
				if (reset) ui.awaitReconnect('10.0.0.1', 'xwrt.lan');
				else ui.awaitReconnect(window.location.host);
			}, 8000);
		}

		async function refresh() {
			if (!body.isConnected) return track(false);
			try { draw(await status()); }
			catch (e) {
				if (pending) flashing(pending === 'reset');
				else track(true);
			}
		}

		async function run(fn, ...args) {
			if (request) return;
			request = true;
			body.querySelectorAll('button').forEach(b => b.disabled = true);
			try {
				const res = await fn(...args);
				if (!res.ok) throw new Error(t('操作冲突或版本已变化，请重新检查。', 'Another job is running or the release changed. Check again.'));
				if (fn === install) pending = args[1];
			} catch (e) {
				ui.addNotification(null, E('p', {}, [ text(e.message) ]));
			} finally {
				request = false;
				body.querySelectorAll('button').forEach(b => b.disabled = false);
				await refresh();
			}
		}

		function draw(s) {
			const p = s.phase, r = s.release;
			if (p === 'flashing' || p === 'resetting') {
				flashing(p === 'resetting');
				return;
			}
			if (busy[p]) track(true);
			else {
				track(false);
				pending = null;
				if (reconnect) { clearTimeout(reconnect); reconnect = null; ui.hideModal(); }
			}

			const content = [
				row(t('设备', 'Device'), s.model),
				row(t('当前版本', 'Installed'), s.current || (s.revision || '').slice(0, 12) || '—')
			];
			if (r && p !== 'checking') {
				const url = releases + '/tag/' + encodeURIComponent(r.tag);
				content.push(row(t('最新发行版', 'Latest release'), E('a', { href: url, target: '_blank', rel: 'noopener noreferrer' }, [ text(r.tag) ])));
				if (r.newer) {
					content.push(row(t('固件大小', 'Image size'), size(r.size)));
					if (r.notes) content.push(row(t('更新内容', 'Release notes'), E('div', { style: 'white-space:pre-wrap;overflow-wrap:anywhere' }, [ text(r.notes) ])));
					if (p === 'ready') content.push(row('SHA-256', E('code', { style: 'overflow-wrap:anywhere' }, [ text(r.sha256) ])));
				}
			}
			if (!s.configured)
				content.push(E('p', { 'class': 'alert-message warning' }, [ t('当前固件缺少正式版本号或发布公钥，在线升级未启用。', 'Online upgrade requires a release tag and a trusted signing key in this firmware.') ]));
			else if (busy[p]) {
				content.push(E('p', { 'class': 'spinning' }, [ busy[p] ]));
				if (p === 'downloading' && r) content.push(E('p', {}, [
					E('progress', { max: r.size, value: s.received }), ' ', size(s.received), ' / ', size(r.size)
				]));
			} else if (errors[p]) content.push(E('p', { 'class': 'alert-message danger' }, [ errors[p] ]));
			else if (p === 'current') content.push(E('p', {}, [ t('没有更新的正式版本。', 'No newer stable release is available.') ]));
			else if (p === 'ready') content.push(E('p', {}, [ t('签名、固件和设备检查均已通过。', 'Signature, image and device checks passed.') ]));

			const actions = [];
			if (writable && s.configured && !busy[p]) {
				if (p === 'ready' && r) {
					actions.push(button(t('删除下载', 'Discard download'), () => run(discard, r.id)), ' ',
						button(t('安装升级', 'Install upgrade'), () => confirmUpgrade(s, mode => run(install, r.id, mode)), true));
				} else {
					actions.push(button(t('检查更新', 'Check for updates'), () => run(check), p !== 'available'));
					if (p === 'available' && r) actions.push(' ', button(t('下载并校验', 'Download and verify'), () => run(download, r.id), true));
				}
			}
			body.replaceChildren(...content, E('div', { 'class': 'cbi-page-actions' }, actions));
		}

		draw(initial);
		return E('div', {}, [
			E('h2', {}, [ t('在线升级', 'Online Upgrade') ]),
			E('p', { 'class': 'cbi-section-descr' }, [
				t('从 XWRT 正式发行版获取固件。升级前请先', 'Install a stable XWRT release. Before upgrading, '),
				E('a', { href: L.url('admin', 'system', 'flash') }, [ t('备份配置', 'back up your settings') ]), zh ? '。' : '.'
			]), body
		]);
	},
	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
