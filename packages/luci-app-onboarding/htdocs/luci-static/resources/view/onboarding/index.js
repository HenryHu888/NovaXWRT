'use strict';
'require view';
'require rpc';
'require novax as nx';

const t = nx.t;
const fields = [
	'wan_mode', 'pppoe_user', 'pppoe_pass', 'static_ip', 'static_netmask', 'static_gateway', 'static_dns',
	'wisp_radio', 'wisp_ssid', 'wisp_key', 'wisp_encryption', 'bypass_ip', 'bypass_gateway',
	'country', 'wifi_profile', 'wifi_ssid', 'wifi_ssid_2g', 'wifi_password', 'wifi_iot_enabled', 'wifi_iot_ssid', 'admin_password', 'wifi_width', 'keep_static_dns'
];
const method = (name, params) => rpc.declare({ object: 'luci.onboarding', method: name, params: params || [], expect: {} });
const get = method('get_state'), save = method('apply', fields), scan = method('scan_wifi');
const tune = method('tune_wifi', ['width']);
const reasons = {
	keep: t('沿用无线设置', 'Existing settings'), relay: t('与上级网络共用射频', 'Shared uplink radio'),
	manual: t('手动上限', 'Manual limit'), startup: t('首次启动由驱动选信道', 'Driver selection at startup'),
	acs: t('由驱动自动选信道', 'Automatic channel selection'), region: t('地区信道组受限', 'Regional limit'),
	busy: t('信道繁忙或底噪高', 'Busy or noisy channel'), channels: t('连续可用信道不足', 'No contiguous block'),
	capability: t('驱动未报告 160 MHz 能力', '160 MHz capability unavailable'),
	primary: t('保留手动信道，当前信道不适用 160 MHz', 'Kept the manual channel at 80 MHz'),
	unknown: t('暂无可靠的射频读数', 'No reliable radio measurements')
};
const check = method('check_network'), progress = method('progress'), skip = method('skip');
const subscribe = method('subscribe_passwall', ['remark', 'url']);
const sleep = n => new Promise(resolve => setTimeout(resolve, n));
const bytes = s => new TextEncoder().encode(s).length;
const home = () => L.url('admin/status/overview');
const messages = {
	admin: t('管理密码需为 8 至 128 字节。', 'Use 8–128 bytes for the administrator password.'),
	password: t('管理密码未能保存。', 'Could not change the administrator password.'),
	pppoe: t('请填写宽带账号和密码。', 'Enter both PPPoE credentials.'),
	address: t('请核对 IP、子网掩码和同网段网关。', 'Check the address, mask and gateway subnet.'),
	wisp: t('请选择频段并填写加密的上级网络信息。', 'Choose a radio and enter a secured uplink.'),
	existing: t('检测到其他上行配置，未更改设置。请先在网络接口或无线页面核对。', 'Existing uplink settings were left intact. Check Interfaces or Wireless.'),
	ap_conflict: t('无线配置已自定义，请保留现有状态，或到无线页面修改。', 'Custom access points detected. Keep the current profile or edit it in Wireless.'),
	relay: t('中继需要分频模式。共用 5 GHz 时，请选自动信道和不超过 80 MHz 的带宽。', 'Use separate bands for a wireless uplink. Share 5 GHz on an automatic channel at up to 80 MHz.'),
	radio_off: t('无线尚未开启。请手动填写上级网络，或先设置地区和无线密码并保存，再扫描。', 'Wi-Fi is off. Enter the uplink manually, or save a region and Wi-Fi password before scanning.'),
	scan_timeout: t('扫描超时，可重试或手动填写。', 'Scan timed out. Retry or enter the network manually.'),
	scan_failed: t('扫描失败，可重试或手动填写。', 'Scan failed. Retry or enter the network manually.'),
	wifi: t('请检查地区、无线名称和密码。', 'Check country, network names and passphrase.'),
	offline: t('尚未获得网络连接。请检查上行接口。', 'Uplink unavailable. Check the WAN interface.'),
	dns: t('DNS 暂时无法解析，稍后可重试。', 'DNS lookup failed. Try again later.'),
	internet: t('外网检测未通过。可稍后重试。', 'Internet check failed. Try again later.'),
	url: t('请检查 HTTPS 订阅地址和名称。', 'Check the HTTPS subscription URL and name.'),
	import_failed: t('订阅未导入，请检查地址和可用节点。', 'Subscription not imported. Check the URL and available nodes.'),
	start_failed: t('代理未通过检查，已恢复原配置并验证直连 DNS。', 'Proxy check failed. Previous settings restored and direct DNS verified.'),
	acl_restored: t('代理未通过检查，已恢复原配置并重启访问控制。', 'Proxy check failed. Previous settings restored and access controls restarted.'),
	restore_failed: t('未能确认代理或 DNS 已恢复，请检查 PassWall 和 DNS 状态。', 'Recovery could not be verified. Check PassWall and DNS.'),
	concurrent: t('检测到其他更改，已停止导入。请核对 PassWall 设置与运行状态。', 'Other changes detected. Import stopped. Check PassWall settings and service status.'),
	profile: t('现有配置需在 PassWall 中手动管理。', 'Manage this configuration in PassWall.'),
	reload_failed: t('设置已保存，但重载未完成。请检查网络与无线状态。', 'Settings saved. Reload incomplete. Check the network and Wi-Fi.'),
	active: t('代理已启用，请在 PassWall 中管理订阅。', 'Manage your active subscription in PassWall.'),
	busy: t('有操作正在进行或有未提交的更改。', 'An operation or unsaved changes are pending.'),
	storage: t('保存未完成，部分设置或密码可能已更改。请重新加载核对。', 'Save incomplete. Some settings or the password may have changed. Reload to verify.'),
	failed: t('操作未完成，请检查连接后重试。', 'Check the connection and try again.')
};

async function waitForJob(limit, live, reconnect) {
	const until = Date.now() + limit;
	do {
		await sleep(reconnect ? 2000 : 1400);
		if (!live()) return {};
		let result;
		try { result = await progress(); }
		catch (err) { if (reconnect) continue; throw err; }
		if (result.phase && result.phase !== 'running') return result;
	} while (Date.now() < until);
	return { phase: 'busy' };
}

function steps(active) {
	return E('ol', { 'class': 'nx-steps', 'aria-label': t('设置进度', 'Setup progress') }, [
		t('1  基础设置', '1  Basics'), t('2  重新连接', '2  Reconnect'), t('3  订阅（可选）', '3  Subscription')
	].map((s, i) => E('li', { 'aria-current': i === active ? 'step' : null }, [s])));
}

function validState(state) {
	const wifi = state?.platform?.has_wifi;
	return !state?.error && state?.ok !== false && typeof state?.completed === 'boolean' &&
		typeof wifi === 'boolean' && ['dhcp', 'pppoe', 'static', wifi ? 'wisp' : 'bypass'].includes(state.wan?.mode) &&
		(!wifi || (Array.isArray(state.wifi?.radios) && Array.isArray(state.wifi?.countries)));
}

return view.extend({
	load() { return get().catch(() => null); },

	render(state) {
		const f = {}, root = E('div', { 'class': 'nx nx-app nx-setup' });
		const body = E('div', { 'class': 'nx-short' });
		const message = E('p', { 'class': 'nx-notice', role: 'status', hidden: '' });
		if (!validState(state)) {
			// A busy radio measurement is not a first boot or a board without Wi-Fi.
			let generation = 0;
			const retry = nx.button(t('重试', 'Retry'), () => read([0]), true);
			const failed = () => {
				retry.disabled = false;
				nx.report(message, t('暂时无法读取设备设置，请稍后重试。', 'Could not read the device settings. Try again shortly.'), true);
			};
			const leave = () => { generation++; failed(); };
			const read = async delays => {
				if (retry.disabled) return;
				retry.disabled = true;
				nx.report(message, t('正在重新读取设备设置…', 'Reading device settings again…'));
				const id = ++generation;
				const live = () => id === generation && root.isConnected;
				for (const delay of delays) {
					await sleep(delay);
					if (!live()) return;
					const current = await this.load();
					if (!live()) return;
					if (!validState(current)) continue;
					const view = await this.render(current);
					if (live()) {
						window.removeEventListener('pagehide', leave);
						root.replaceWith(view);
					}
					return;
				}
				failed();
			};
			body.append(nx.section(t('当前设置', 'Current settings'), [
				message, E('div', { 'class': 'nx-actions' }, [retry])
			]));
			root.append(nx.title(t('快速设置', 'Quick setup')), body);
			window.addEventListener('pagehide', leave);
			return nx.ready.then(() => { read([1400, 2800]); return root; });
		}
		const wan = state.wan, wifi = state.wifi || {}, hasWifi = state.platform.has_wifi;
		const input = (id, value, type, placeholder) => (f[id] = nx.input(id, value, type, placeholder));
		const select = (id, entries, value) => (f[id] = nx.select(id, entries, value));
		const row = nx.line, section = nx.section;
		const report = (msg, error) => nx.report(message, msg, error);
		const error = code => report(messages[code] || messages.failed, true);
		const done = nx.link(t('返回概览', 'Overview'), 'admin/status/overview');
		const admin = input('admin_password', '', 'password', state.completed ? t('留空保持不变', 'Leave blank to keep') : t('至少 8 字节', 'At least 8 bytes'));
		const confirm = input('confirm', '', 'password');
		const modes = [['dhcp', t('自动获取 IP（DHCP）', 'Automatic (DHCP)')], ['pppoe', 'PPPoE'], ['static', t('静态 IP', 'Static IP')]];
		modes.push(hasWifi ? ['wisp', t('无线中继', 'Wireless uplink')] : ['bypass', t('旁路由', 'Side router')]);
		const mode = select('wan_mode', modes, wan.mode);
		const ppp = E('div', {}, [
			row(t('宽带账号', 'Username'), input('pppoe_user')),
			row(t('宽带密码', 'Password'), input('pppoe_pass', '', 'password'))
		]);
		const savedDns = Array.isArray(wan.static_dns) ? wan.static_dns.join(' ') : wan.static_dns || '';
		const keepDns = () => wan.proto === 'static' && f.static_dns.value === savedDns;
		const fixed = E('div', {}, [
			row(t('IPv4 地址', 'IPv4 address'), input('static_ip', wan.static_ip)),
			row(t('子网掩码', 'Subnet mask'), input('static_netmask', wan.static_netmask || '255.255.255.0')),
			row(t('网关', 'Gateway'), input('static_gateway', wan.static_gateway)),
			row('DNS', input('static_dns', savedDns, 'text', wan.proto === 'static' ? t('保持现有设置', 'Keep current setting') : t('默认使用网关', 'Use gateway by default')),
				savedDns ? t('原样保存会保留全部地址。可改为一个 IPv4 地址，或清空以使用网关。', 'Keep all addresses unchanged, enter one IPv4 address, or clear to use the gateway.') : '')
		]);
		const side = E('div', {}, [
			row(t('管理地址', 'Management address'), input('bypass_ip', wan.lan_ip)),
			row(t('主路由地址', 'Upstream gateway'), input('bypass_gateway', wan.lan_gateway),
				t('此模式关闭本机 DHCP 与 RA。', 'Disables DHCP and router advertisements.'))
		]);
		const results = E('div', { role: 'status' });
		const scanNote = text => results.replaceChildren(E('small', {}, [text]));
		const scanButton = nx.button(t('扫描网络', 'Scan networks'), async () => {
			scanButton.disabled = true;
			try {
				scanNote(t('正在扫描…', 'Scanning…'));
				const res = await scan(), list = res.results || [];
				if (!res.ok) return scanNote(messages[res.error] || messages.scan_failed);
				if (!list.length) return scanNote(t('未发现可用网络，可手动填写。', 'No results. Enter the network manually.'));
				const pick = nx.select('scan', [['', t('选择网络', 'Choose network')], ...list.map((ap, i) =>
					[String(i), ap.ssid + ' · ' + ap.band + ' · ' + ap.signal + ' dBm'])]);
				pick.onchange = () => {
					const ap = list[pick.value];
					if (!ap) return;
					f.wisp_ssid.value = ap.ssid;
					f.wisp_radio.value = ap.radio;
					f.wisp_encryption.value = ap.encryption;
					toggle();
				};
				results.replaceChildren(row(t('扫描结果', 'Results'), pick, messages[res.partial] || ''));
			} catch (_) { scanNote(messages.scan_failed); }
			finally { scanButton.disabled = false; }
		});
		const wisp = E('div', {}, [
			row(t('中继频段', 'Radio'), select('wisp_radio', (wifi.radios || []).map(r => [r.name, r.band === '2g' ? '2.4 GHz' : '5 GHz']), wifi.wisp_radio)),
			row(t('上级网络', 'Upstream SSID'), input('wisp_ssid', wifi.wisp_ssid)), scanButton, results,
			row(t('安全模式', 'Security'), select('wisp_encryption', [['psk2', 'WPA2'], ['sae-mixed', 'WPA2/WPA3'], ['sae', 'WPA3']], wifi.wisp_encryption)),
			row(t('上级密码', 'Uplink password'), input('wisp_key', '', 'password', wifi.wisp_saved ? t('原网络可留空', 'Leave blank for the same network') : ''))
		]);
		const profiles = [['split', t('分频 · WPA2/WPA3', 'Separate bands · WPA2/WPA3')], ['mlo', 'Wi-Fi 7 MLO · WPA3'],
			['keep', t('保持现有状态', 'Keep current settings')]];
		const profile = select('wifi_profile', profiles, state.completed || wifi.has_key ? 'keep' : 'split');
		const region = select('country', [['', t('选择使用地区', 'Choose region')], ...(wifi.countries || []).map(c => [c,c])],
			wifi.has_key ? wifi.radios?.[0]?.country : '');
		const current = wifi.width || {};
		const width = select('wifi_width', [
			['auto', t('自动 · 优先 160 MHz', 'Auto · prefer 160 MHz')],
			['80', t('手动 · 80 MHz', 'Manual · 80 MHz')],
			['160', t('手动 · 160 MHz', 'Manual · 160 MHz')],
			['keep', t('保留原信道和带宽', 'Preserve channel and width')]
		], wifi.has_key || state.completed ? 'keep' : 'auto');
		const widthState = E('div', { id: 'nx-width-state', 'class': 'nx-band-state', role: 'status' });
		const widthNote = E('small', { id: 'nx-width-note' });
		width.setAttribute('aria-describedby', 'nx-width-state nx-width-note');
		function showWidth(v) {
			if (v.disabled) {
				widthState.append(E('small', {}, [t('5 GHz 尚未开启', '5 GHz is off')]));
				return;
			}
			const reading = (label, value) => E('span', {}, [E('small', {}, [label]), E('strong', {}, [value])]);
			if (v.actual && v.actual_channel)
				widthState.append(reading(t('实测信道 ', 'Reported channel ') + v.actual_channel, v.actual));
			else widthState.append(E('small', {}, [t('暂无线宽读数', 'Width unavailable')]));
			if (v.requested) widthState.append(reading(t('配置', 'Configured'), v.requested));
			if (reasons[v.reason]) {
				widthState.dataset.reason = v.reason;
				widthState.append(E('small', {}, [reasons[v.reason]]));
			}
		}
		showWidth(current);
		const tuneButton = nx.button(t('仅应用带宽', 'Apply width only'), async () => {
			tuneButton.disabled = true;
			try {
				const result = await tune(width.value);
				if (!tuneButton.isConnected) return;
				if (!result.ok) return error(result.error);
				widthState.dataset.reason = result.reason;
				widthState.textContent = [result.width, reasons[result.reason],
					result.changed ? t('正在重载无线，重新连接后可查看实测值。', 'Reloading Wi-Fi. Reconnect for readings.') : t('已保存', 'Saved')].join(' · ');
				width.value = 'keep';
			} catch (_) { if (tuneButton.isConnected) error('failed'); }
			finally { toggle(); }
		});
		const widthFields = row(t('5 GHz 带宽', '5 GHz width'), width);
		widthFields.classList.add('nx-width');
		width.parentNode.append(widthState, widthNote, E('div', { 'class': 'nx-actions', role: 'group',
			'aria-label': t('带宽设置', 'Channel width settings') }, [tuneButton]));
		const name = input('wifi_ssid', wifi.ssid || 'NovaXWRT-5G');
		const nameRow = row('5 GHz', name);
		const name2 = row('2.4 GHz', input('wifi_ssid_2g', wifi.ssid_2g || 'NovaXWRT-2.4G'));
		const iot = input('wifi_iot_enabled', wifi.iot_enabled, 'checkbox');
		const iotName = row(t('设备网络名称', 'Device SSID'), input('wifi_iot_ssid', wifi.iot_ssid || 'NovaXWRT-IoT'));
		const radioFields = E('div', {}, [
			row(t('国家或地区', 'Region'), region), nameRow, name2,
			row(t('无线密码', 'Wi-Fi password'), input('wifi_password', '', 'password', t('两频共用，8 至 63 字节', '8–63 bytes, shared by both bands'))),
			E('details', wifi.iot_enabled ? { open: '' } : {}, [
				E('summary', {}, [ t('旧设备兼容', 'Legacy devices') ]),
				row(t('另开 2.4 GHz WPA2 网络', 'Extra 2.4 GHz WPA2 network'), iot), iotName,
				E('small', {}, [ t('共用无线密码和局域网。', 'Shares the Wi-Fi passphrase and LAN.') ])
			])
		]);
		function shared5() {
			return !wisp.hidden && wifi.radios?.some(r => r.name === f.wisp_radio.value && r.band === '5g');
		}
		function toggle() {
			ppp.hidden = mode.value !== 'pppoe';
			fixed.hidden = mode.value !== 'static';
			side.hidden = mode.value !== 'bypass';
			wisp.hidden = mode.value !== 'wisp';
			profile.options[1].disabled = !wisp.hidden;
			if (!wisp.hidden && profile.value === 'mlo') profile.value = 'split';
			radioFields.hidden = profile.value === 'keep';
			widthFields.hidden = radioFields.hidden && (!state.completed || current.disabled || !wifi.has_key);
			width.options[3].disabled = !wifi.has_key;
			if (width.options[3].disabled && width.value === 'keep') width.value = 'auto';
			tuneButton.hidden = !radioFields.hidden;
			tuneButton.disabled = width.value === 'keep';
			widthNote.textContent = !wisp.hidden && wifi.mlo_enabled && profile.value === 'keep' ?
				t('当前为 MLO，请先选择分频模式。', 'MLO is active. Select separate bands first.') :
				shared5() ? t('中继共用 5 GHz，带宽上限为 80 MHz。若已固定信道或配置 160 MHz，请选择自动。', 'Shared 5 GHz is limited to 80 MHz. Select Auto for a fixed channel or a 160 MHz profile.') :
				width.value === 'keep' ? '' : [
				width.value === 'auto' && widthState.dataset.reason !== 'acs' ? t('驱动自动选信道。', 'Automatic channel selection.') : '',
				width.value !== '80' ? t('160 MHz 可能需要等待 DFS 检查，受限时回退至 80 MHz。', 'DFS may delay startup. Limited radios fall back to 80 MHz.') : '',
				radioFields.hidden ? t('仅更改 5 GHz，重载会短暂断开无线。', 'Changes only 5 GHz. Reloading briefly disconnects Wi-Fi.') :
					t('2.4 GHz 使用 20 MHz 减少干扰。', '2.4 GHz uses 20 MHz to limit interference.')
			].filter(Boolean).join(' ');
			name2.hidden = profile.value === 'mlo';
			nameRow.querySelector('label').textContent = name2.hidden ? t('网络名称', 'SSID') : '5 GHz';
			iotName.hidden = !iot.checked;
		}
		mode.onchange = f.wisp_radio.onchange = profile.onchange = iot.onchange = width.onchange = toggle;
		toggle();

		function invalid(control, text) {
			control.setAttribute('aria-invalid', 'true');
			control.focus();
			control.oninput = () => { control.removeAttribute('aria-invalid'); report(''); };
			report(text, true);
			return false;
		}
		function validate() {
			if ((!state.completed || admin.value) && (bytes(admin.value) < 8 || bytes(admin.value) > 128))
				return invalid(admin, messages.admin);
			if (admin.value !== confirm.value) return invalid(confirm, t('两次密码不一致。', 'Passwords do not match.'));
			if (!ppp.hidden && (!f.pppoe_user.value.trim() || !f.pppoe_pass.value))
				return invalid(f.pppoe_user.value.trim() ? f.pppoe_pass : f.pppoe_user, messages.pppoe);
			if (!wisp.hidden && wifi.mlo_enabled && profile.value === 'keep') return invalid(profile, messages.relay);
			if (shared5() && width.value === 'keep' && current.requested === 'EHT160') return invalid(width, messages.relay);
			const same = wifi.wisp_saved && !f.wisp_key.value && f.wisp_ssid.value === wifi.wisp_ssid &&
				f.wisp_encryption.value === wifi.wisp_encryption;
			if (!wisp.hidden && (!f.wisp_ssid.value || !same && bytes(f.wisp_key.value) < 8))
				return invalid(f.wisp_ssid.value ? f.wisp_key : f.wisp_ssid, messages.wisp);
			if (!fixed.hidden || !side.hidden) {
				const ids = side.hidden ? ['static_ip','static_netmask','static_gateway','static_dns'] : ['bypass_ip','bypass_gateway'];
				for (const id of ids) {
					const v = f[id].value;
					if (id === 'static_dns' && (!v || keepDns())) continue;
					if (v.split('.').length !== 4 || v.split('.').some(x => !/^(0|[1-9]\d{0,2})$/.test(x) || +x > 255))
						return invalid(f[id], messages.address);
				}
			}
			if (hasWifi && !radioFields.hidden) {
				if (!region.value) return invalid(region, t('请选择实际使用地区。', 'Choose the operating region.'));
				const names = [name];
				if (!name2.hidden) names.push(f.wifi_ssid_2g);
				if (iot.checked) names.push(f.wifi_iot_ssid);
				const seen = new Set();
				for (const field of names) {
					if (!field.value.trim() || bytes(field.value) > 32 || seen.has(field.value))
						return invalid(field, t('名称须唯一，最长 32 字节。', 'Use distinct names up to 32 bytes.'));
					seen.add(field.value);
				}
				if (bytes(f.wifi_password.value) < 8 || bytes(f.wifi_password.value) > 63)
					return invalid(f.wifi_password, t('无线密码需要 8 至 63 字节。', 'Use 8–63 bytes for Wi-Fi.'));
			}
			return true;
		}

		function subscription() {
			for (const action of actions) action.hidden = true;
			const back = nx.link(t('稍后再说', 'Later'), 'admin/status/overview');
			const ready = E('div');
			const waiting = t('正在确认订阅状态…', 'Checking subscription status…');
			const status = E('p', { 'class': 'nx-muted', role: 'status' }, [waiting]);
			let refresh = true, left = false;
			const live = () => !left && status.isConnected;
			const retry = nx.button(t('检查网络', 'Check connectivity'), () => update(refresh ? null : check), true);
			retry.hidden = true;

			function form() {
				status.textContent = t('外网与 DNS 检查通过。', 'Internet and DNS checks passed.');
				const url = nx.input('url', '', 'password', 'https://');
				const group = nx.input('group', '', 'text', t('主订阅', 'Main'));
				const run = nx.button(t('导入并启用', 'Import and enable'), () => {
					if (!run.isConnected || run.disabled) return;
					const address = url.value.trim(), remark = group.value.trim(), size = bytes(address);
					if (size < 10 || size > 2048 || !/^https:\/\/[a-zA-Z0-9.-]+(:[0-9]{1,5})?([\/?][^\s\x00-\x1f\x7f"'<>\\$\x60]*)?$/.test(address))
						return invalid(url, messages.url);
					if (bytes(remark) > 48) return invalid(group, t('订阅名称最长 48 字节。', 'Use up to 48 bytes for the name.'));
					if (/[\x00-\x1f\x7f\\'"$\x60]/.test(remark) || remark.toLowerCase() === 'default') return invalid(group, messages.url);
					run.disabled = url.disabled = group.disabled = true;
					update(subscribe, remark, address);
					url.value = '';
				}, true);
				ready.replaceChildren(row(t('订阅地址', 'Subscription URL'), url),
					E('details', {}, [E('summary', {}, [ t('更多选项', 'Options') ]), row(t('名称', 'Name'), group)]), run);
				url.focus();
			}

			function again(code, reread = false) {
				ready.replaceChildren();
				status.textContent = '';
				refresh = reread;
				if (code) error(code);
				else status.textContent = t('直连与 DNS 可独立工作。', 'Direct access and DNS work independently.');
				retry.textContent = refresh ? t('刷新状态', 'Refresh status') : code ? t('重新检查', 'Check again') : t('检查网络', 'Check connectivity');
				retry.hidden = false;
			}

			async function update(action, ...args) {
				if (!live() || retry.disabled) return;
				retry.disabled = true;
				report('');
				status.textContent = action === subscribe ? t('正在导入并检查代理…', 'Importing and checking the proxy…') :
					action === check ? t('正在检查上行连接和 DNS…', 'Checking uplink and DNS…') : waiting;
				try {
					const start = action && await action(...args);
					if (!live()) return;
					const until = Date.now() + (action === check && start.ok ? 18000 : 90000);
					let job = await progress(), retried = false;
					while (live() && Date.now() < until) {
						if (!job.phase) return again('failed', true);
						if (job.phase === 'running') {
							if (!start?.ok) status.textContent = t('正在等待后台任务完成…', 'Waiting for the current task to finish…');
							job = await waitForJob(until - Date.now(), live);
							continue;
						}
						// Import temporarily sets enabled before the service check can roll it back.
						// Discard the snapshot if a different task started during get_state.
						const current = await get();
						if (!live()) return;
						const final = await progress();
						if (!live()) return;
						if (final.phase !== job.phase) { job = final; continue; }
						// Two tabs can briefly contend for the radio measurement in get_state.
						if (current.error === 'busy' && !retried) {
							retried = true;
							await sleep(1400);
							continue;
						}
						if (typeof current.passwall?.enabled !== 'boolean') return again(current.error || 'failed', true);
						const idle = ['idle', 'applied', 'ready'].includes(final.phase);
						retry.hidden = true;
						if (current.passwall.enabled) {
							ready.replaceChildren();
							if (final.phase === 'enabled') {
								status.textContent = t('代理已启用，导入节点数 ', 'Proxy enabled. Nodes imported ') + final.count;
								back.textContent = t('完成', 'Finish');
							} else if (idle) status.textContent = messages.active;
							else again(final.phase, true);
							return;
						}
						if (!idle) return again(final.phase);
						if (!action) return again();
						if (start && !start.ok) return again(start.error === 'active' ? 'failed' : start.error);
						if (action === check && final.phase === 'ready') return form();
						return again('failed');
					}
					if (live()) again('busy', true);
				} catch (_) { if (live()) again('failed', true); }
				finally { retry.disabled = false; }
			}

			report('');
			body.replaceChildren(steps(2), section(t('PassWall 订阅', 'PassWall subscription'), [
				status, ready, message, E('div', { 'class': 'nx-actions' }, [retry, back, nx.link('PassWall', 'admin/services/passwall')])
			]));
			window.addEventListener('pagehide', event => {
				left = true;
				if (event.persisted) window.addEventListener('pageshow', () => { if (status.isConnected) subscription(); }, { once: true });
			}, { once: true });
			// On a direct #subscription load, LuCI mounts the view after render resolves.
			nx.ready.then(() => setTimeout(() => update(), 0));
		}

		async function reconnect(result) {
			for (const action of actions) action.hidden = true;
			const dest = new URL(L.url('admin/system/onboarding'), window.location.href);
			if (result.redirect_ip && result.redirect_ip !== wan.lan_ip) dest.hostname = result.redirect_ip;
			dest.hash = 'subscription';
			report(t('正在应用设置…', 'Applying settings…'));
			body.replaceChildren(steps(1), section(t('重新连接', 'Reconnect'), [
				E('p', {}, [ result.wifi_changed ? t('请连接设置后的网络，再继续。', 'Reconnect to the configured network.') :
					t('请保持连接，等待网络重新加载。', 'Stay connected while the network reloads.') ]),
				message, E('div', { 'class': 'nx-actions' }, [
					E('a', { href: dest.href }, [ t('重新打开设置', 'Reopen setup') ]),
					E('a', { href: new URL(home(), dest).href }, [ t('完成', 'Finish') ])
				])
			]));
			await sleep(3400);
			if (!root.isConnected) return;
			if (dest.host !== location.host) { window.location.assign(dest.href); return; }
			const res = await waitForJob(50000, () => root.isConnected, true);
			if (!root.isConnected) return;
			if (res.phase !== 'applied') {
				report(messages[res.phase] || t('确认网络已连接后，重新打开设置。', 'Reconnect, then reopen setup.'), true);
				return;
			}
			if (state.passwall?.installed) subscription();
			else window.location.replace(home());
		}

		const submit = nx.button(t('保存并应用', 'Save and apply'), async () => {
			report('');
			if (!validate()) return;
			submit.disabled = true;
			for (const action of actions) action.disabled = true;
			try {
				const result = await save(...fields.map(id => id === 'keep_static_dns' ? keepDns() : id === 'wifi_width' && widthFields.hidden ? 'keep' :
					f[id].type === 'checkbox' ? f[id].checked : f[id].value));
				if (!result.ok) return error(result.error);
				for (const el of Object.values(f)) if (el.type === 'password') el.value = '';
				await reconnect(result);
			} catch (_) { error('failed'); }
			finally {
				submit.disabled = false;
				for (const action of actions) action.disabled = false;
			}
		}, true);
		const later = nx.button(t('跳过向导', 'Skip setup'), async () => {
			try { if ((await skip()).ok) window.location.replace(home()); else error('storage'); }
			catch (_) { error('failed'); }
		});
		const account = section(t('管理员', 'Administrator'), [
			row(t('管理密码', 'Password'), admin), row(t('确认密码', 'Confirm'), confirm)
		]);
		const uplink = section(t('上网方式', 'Internet'), [row(t('连接方式', 'Protocol'), mode), ppp, fixed, side, wisp]);
		body.append(steps(0));
		if (hasWifi) body.append(E('div', { 'class': 'nx-basics' }, [account, uplink]),
			section(t('无线网络', 'Wireless'), [row(t('模式', 'Mode'), profile), radioFields, widthFields], [], 'wireless'));
		else body.append(account, uplink);
		body.append(message, E('div', { 'class': 'nx-foot nx-actions' }, [state.completed ? done : later, submit]));
		const actions = [];
		if (state.completed && state.passwall?.installed) actions.push(nx.button(t('设置订阅', 'Subscription'), subscription));
		root.append(nx.title(t('快速设置', 'Quick setup'), actions), body);
		if (state.completed && location.hash === '#subscription') subscription();
		return nx.ready.then(() => root);
	},
	handleSaveApply: null, handleSave: null, handleReset: null
});
