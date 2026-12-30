'use strict';
'require view';
'require rpc';
'require poll';
'require novax as nx';

const styles = nx.loadStyle('view/novax_devices/index.css');

const method = (method, params = []) => rpc.declare({ object: 'luci.novax_devices', method, params, expect: {} });
const list = method('list'), progress = method('progress');
const rename = method('rename', ['id', 'mac', 'before', 'value']);
const change = method('policy', ['id', 'mac', 'before', 'choice', 'before_route', 'route']);
const ipv6 = method('ipv6', ['id', 'mac', 'before', 'enabled', 'ports', 'dual', 'native']);
const routeNames = { follow: '跟随全局', all: '全量代理', split: '按规则分流' };
const states = { online: '在线', stale: '陈旧', unknown: '待确认' };
const reasons = {
	absent: '未安装 PassWall。', disabled: 'PassWall 已关闭，当前不下发代理策略。',
	empty: '没有可用节点，未开启代理。请先在 PassWall 添加节点或导入订阅。',
	global: '全局节点不可用，请在 PassWall 检查。', profile: '当前配置与本固件的双栈 TProxy 或 DNS 路径不兼容。',
	stopped: '未检测到正在运行的 PassWall 节点。', conflict: '已有外部 ACL 可能匹配此设备，请先在 PassWall 核对。',
	dormant: '打开 ACL 会同时启用已有规则，请先在 PassWall 核对。',
	identity: '需要在主 LAN 确认当前源 MAC。仅有租约、绑定、其他 VLAN 或链路地址时不可下发。',
	port: '请输入 1 至 65535 的端口号，多个端口用逗号分隔。同一协议的端口不可重复。',
	sync6: 'IPv6 已保存，运行状态未确认。请重新应用并检查「IPv6 与 DNS」。',
	endpoint: '全量代理需要有效的代理节点或 URLTest 组。分流节点须有明确的默认代理出口。',
	missing: '所选节点已失效，请重新选择或恢复继承。', name: '请使用不超过 72 字节的名称，不能包含控制符或尖括号。',
	changed: '设备或配置已变化，请刷新后重试。', busy: '正在处理其他更改，请稍后重试。',
	storage: '未能安全保存配置，请检查可用空间。', read: '暂时无法读取设备数据。',
	restored: '新策略未通过运行检查，已恢复原配置。', concurrent: '检测到并发修改，已停止回写。请检查 PassWall。',
	verify: '已恢复原配置，运行检查未通过。请检查 PassWall 和 DNS。', running: '正在应用并检查 PassWall…',
	applied: '策略已应用。', saved: '已移除独立规则，PassWall 保持关闭。'
};
const addressState = { REACHABLE: '已确认', STALE: '陈旧', PROBE: '确认中', DELAY: '确认中', PERMANENT: '静态邻居',
	leased: '租约', bound: '已绑定', reused: '地址已复用', mismatch: '租约与当前邻居不一致', expired: '过期或未绑定' };
const band = b => ({ '2g': '2.4 GHz', '5g': '5 GHz', '6g': '6 GHz' }[b] || '频段未知');
const nameOf = r => r.alias || r.name || (r.mac ? '未命名设备' : '未关联的 IPv6 租约');
const field = (tag, cls, text) => E(tag, { 'class': cls }, [text]);
const small = text => field('small', 'nd-sub', text);
const btn = (label, fn, cls) => E('button', { 'class': 'btn cbi-button ' + (cls || ''), type: 'button', click: fn }, [label]);
const arp = a => a.src === 'ARP' || a.src === 'NDP';
const fresh = a => !['expired','reused','mismatch'].includes(a.state);
const unique = a => Array.from(new Set(a));
function publicStatus(r, data) {
	if (!r.ipv6?.enabled) return '已关闭';
	if (!data.prefix) return '等待可用的 PD 前缀';
	if (!data.ra) return '定向 RA 未就绪';
	return r.ipv6.addresses.length ? '已关联公网地址' : '等待确认设备地址';
}
function age(seconds) {
	if (seconds == null) return '未确认';
	if (seconds < 1) return '刚刚';
	if (seconds < 60) return seconds + ' 秒前';
	if (seconds < 3600) return Math.floor(seconds / 60) + ' 分钟前';
	return Math.floor(seconds / 3600) + ' 小时前';
}
function duration(n) {
	return n === 4294967295 || n === -1 ? '长期' : n < 60 ? '不足 1 分钟' :
		n < 3600 ? Math.floor(n / 60) + ' 分钟' : Math.floor(n / 3600) + ' 小时';
}
function policyName(r, proxy) {
	const p = r.policy;
	if (p.missing) return '节点失效';
	if (p.choice === 'direct') return '直连';
	const mode = p.route && p.route !== 'follow' ? ' · ' + routeNames[p.route] : '';
	if (p.choice !== 'inherit') return (proxy.nodes.find(n => n.id === p.choice)?.label || '节点失效') + mode;
	if (p.external) return '外部 ACL';
	return (proxy.active || mode ? '继承全局' : '未单独设置') + mode;
}
function addresses(r, now) {
	const out = [], group = new Map();
	for (const item of r.addresses) {
		if (!group.has(item.ip)) group.set(item.ip, []);
		group.get(item.ip).push(item);
	}
	for (const [ip, list] of group) {
		const lines = [field('bdi', 'nd-value', ip)];
		for (const a of list) {
			const bits = [a.src, addressState[a.state]];
			if (a.instance) bits.push('实例 ' + a.instance);
			if (a.age != null) bits.push(age(a.age));
			if (a.duid) bits.push('DUID ' + a.duid, 'IAID ' + a.iaid);
			if (a.state === 'leased') {
				const ttl = a.until ? a.until - now : a.lifetime ?? a.valid ?? -1;
				bits.push('有效期 ' + duration(ttl));
			}
			lines.push(small(bits.filter(Boolean).join(' · ')));
		}
		out.push(E('li', {}, lines));
	}
	if (!out.length) out.push(E('li', {}, ['只有 MAC 记录，地址未知']));
	return E('section', {}, [E('h4', {}, ['地址与来源']), E('ul', {}, out)]);
}
function connections(r) {
	const out = r.links.map(l => {
		const title = [band(l.band), l.id != null ? '链路 ' + l.id : '', l.channel ? '信道 ' + l.channel : '', l.mode];
		const stats = [l.authorized === false ? '未授权' : '已关联', l.signal ? l.signal + ' dBm' : ''];
		if (l.txrate || l.rxrate) stats.push('收 / 发 ' + [l.rxrate, l.txrate].map(n => n ? +(n / 1000).toFixed(1) : '—').join(' / ') + ' Mbps');
		stats.push(l.delta == null ? '流量待采样' : l.delta > 0 ? '采样间收发 ' + l.delta.toLocaleString() + ' B' : '采样间无增量');
		return E('li', {}, [E('strong', {}, [title.filter(Boolean).join(' · ')]), small(l.mac + ' · ' + l.ifname),
			small(stats.filter(Boolean).join(' · '))]);
	});
	if (!out.length) out.push(E('li', {}, [r.ports.length ? r.ports.join(' / ') : '未确认接入端口']));
	return E('section', {}, [E('h4', {}, [r.mld ? 'MLO 链路' : '接入链路']), E('ul', {}, out),
		small([r.network, r.dev, ...r.evidence].filter(Boolean).join(' · '))]);
}
function summary(r) {
	const ordered = r.addresses.filter(fresh).sort((a, b) => Number(arp(b)) - Number(arp(a)));
	const v4 = unique(ordered.filter(a => !a.ip.includes(':')).map(a => a.ip));
	const v6 = unique(ordered.filter(a => a.ip.includes(':')).map(a => a.ip));
	const main = v4[0] || v6[0] || (r.addresses.length ? '无有效地址' : '地址未知');
	const rest = [v4.length > 1 ? '+' + (v4.length - 1) + ' IPv4' : '', v4.length && v6.length ? v6[0] : '',
		v6.length > 1 ? '+' + (v6.length - 1) : ''].filter(Boolean).join(' ');
	const src = ordered.find(a => a.ip === main);
	const observed = !src ? (r.addresses.length ? '旧记录' : r.mac ? '仅 MAC' : '仅租约') : (arp(src) ? src.src : addressState[src.state]);
	return [field('bdi', 'nd-value', main), small(rest || observed)];
}

return view.extend({
	load() { return list(); },
	render(data) {
		const root = E('div', { 'class': 'nx nx-app nx-devices' });
		const ro = !L.hasViewPermission();
		const info = E('span', { 'class': 'nd-status', role: 'status' });
		const count = E('span', { 'class': 'nd-count', role: 'status' });
		const search = E('input', { type: 'search', 'aria-label': '搜索设备', placeholder: '名称、地址、MAC 或端口', autocomplete: 'off' });
		const select = E('select', { 'aria-label': '筛选设备' },
			[['all','全部设备'], ['online','在线'], ['wireless','无线'], ['wired','有线 / 桥接'], ['unknown','待确认或陈旧'], ['custom','独立策略'], ['public6','已授权公网 IPv6']]
				.map(([v, n]) => E('option', { value: v }, [n])));
		const tbody = E('tbody'), table = E('table', { 'class': 'table cbi-section-table', 'aria-label': '终端设备列表' }, [
			E('thead', {}, [E('tr', { 'class': 'tr table-titles' }, ['设备', '地址', '接入', '分流'].map(s => E('th', { 'class': 'th', scope: 'col' }, [s])))]), tbody
		]);
		const note = E('p', { 'class': 'nd-note nx-muted' });
		let open, loading = false, writing = false, lastFresh = 0, pending, result;
		const refresh = btn('刷新', () => update(true), 'cbi-button-neutral');
		function message(code, success) {
			info.textContent = reasons[code] || code || '';
			info.classList.toggle('nd-error', !success);
		}
		function publicPanel(r, id) {
			const v = r.ipv6, panel = E('section', { 'class': 'nd-ipv6' });
			const detail = E('div', {}, [E('h4', {}, ['公网 IPv6']), E('strong', {}, [publicStatus(r, data)])]);
			for (const ip of v.addresses) detail.append(field('bdi', 'nd-value', ip));
			detail.append(small(v.dual ? '允许访问白名单外的公网 IPv6。' : '默认只允许访问 IPv6 白名单目标。'));
			if (v.native) detail.append(small('IPv6 原生直连已开启，对端可见设备公网 IPv6。'));
			panel.append(detail);
			if (ro || (!r.can_target && !v.enabled)) {
				detail.append(small(ro ? '允许入站 · ' + (v.ports.join('、') || '无') : reasons.identity));
				return panel;
			}
			const toggle = nx.input(id + '-public', v.enabled, 'checkbox');
			detail.append(nx.line('允许公网 IPv6', toggle));
			const dual = nx.input(id + '-dual', !!v.dual, 'checkbox');
			const outbound = E('div', {}, [
				nx.line('允许访问白名单外的公网 IPv6', dual),
				small('开启后，普通域名可返回 A 和 AAAA，也可访问直接获得的公网 IPv6 地址。强制 IPv6 和原有分流仍生效。直连时对端可见设备公网地址。')
			]);
			const native = nx.input(id + '-native6', !!v.native, 'checkbox');
			outbound.append(nx.line('IPv6 原生直连', native),
				small('只对已获准的原生 IPv6 生效，优先于代理模式。对端可见设备真实公网 IPv6。IPv4 和局部 FakeIP 保留原策略，入站端口不变。'));
			detail.append(outbound);
			if (!r.can_target) detail.append(small('当前只能撤销授权或移除端口。'));
			const fields = E('div', { 'class': 'nd-ports' }, [E('h4', {}, ['允许公网入站的端口'])]);
			const groups = [['tcp', 'TCP'], ['udp', 'UDP'], ['both', 'TCP + UDP']].map(([proto, label]) => {
				const values = v.ports.filter(entry => entry.startsWith(proto + ':')).map(entry => entry.split(':')[1]);
				const input = nx.input(id + '-' + proto, values.join(', '), 'text', '留空不开放');
				input.oninput = () => input.removeAttribute('aria-invalid');
				fields.append(nx.line(label, input));
				return { proto, input };
			});
			fields.append(small('多个端口用逗号分隔。入站和对应回包直连。关闭公网 IPv6 会移除全部入站授权。'));
			const off = small('关闭并应用后会移除全部入站授权。');
			function display() {
				fields.hidden = outbound.hidden = !toggle.checked;
				dual.disabled = !r.can_target && !v.dual;
				native.disabled = (!r.can_target || r.policy.external) && !v.native;
				off.hidden = toggle.checked || !v.enabled;
			}
			toggle.onchange = display;
			display();
			const feedback = E('div', { 'class': 'nx-notice', role: 'status' });
			const save = btn('应用 IPv6', async () => {
				if (writing) return;
				const ports = [], seen = new Set();
				if (toggle.checked) for (const { proto, input } of groups) {
					for (const port of input.value.trim().split(/[，,\s]+/).filter(Boolean)) {
						const keys = (proto === 'both' ? ['tcp', 'udp'] : [proto]).map(p => p + ':' + port);
						if (!/^[1-9][0-9]{0,4}$/.test(port) || Number(port) > 65535 || keys.some(k => seen.has(k))) {
							input.setAttribute('aria-invalid', 'true');
							input.focus();
							return nx.report(feedback, reasons.port, true);
						}
						keys.forEach(k => seen.add(k));
						ports.push(proto + ':' + port);
					}
				}
				writing = save.disabled = true;
				try {
					const res = await ipv6(r.id, r.mac, v.before, toggle.checked, ports, toggle.checked && dual.checked, toggle.checked && native.checked);
					if (!res.ok && res.error !== 'sync6') return nx.report(feedback, reasons[res.error] || reasons.storage, true);
					writing = false;
					await update(true);
					message(res.ok ? '设备 IPv6 策略已应用。' : 'sync6', res.ok);
				} catch (_) { nx.report(feedback, '无法确认结果，请刷新。', true); }
				finally { writing = save.disabled = false; }
			}, 'cbi-button-apply nx-primary');
			panel.append(E('div', {}, [fields, off, E('div', { 'class': 'nx-actions' }, [save]), feedback]));
			return panel;
		}
		function rowDetails(r, id) {
			const p = r.policy, proxy = data.proxy;
			const title = E('div', { 'class': 'nd-heading' }, [
				...(r.mld || !r.mac ? [E('strong', {}, [r.mld ? 'MLD ' + r.mac : '无可验证的 MAC'])] : []),
				small('最近可见 · ' + age(r.age))
			]);
			const feedback = E('div', { role: 'status', 'class': 'nd-result' });
			function report(code, ok) {
				feedback.textContent = reasons[code] || code;
				feedback.classList.toggle('nd-error', !ok);
			}
			if (result?.id === r.id) report(result.code, result.ok);
			if (!ro && r.mac && r.dev === data.lan) {
				const toggleName = btn('命名', () => {
					editor.hidden = !editor.hidden;
					toggleName.setAttribute('aria-expanded', String(!editor.hidden));
					if (!editor.hidden) input.focus();
				}, 'cbi-button-edit');
				const input = E('input', { type: 'text', 'aria-label': '设备备注', placeholder: '留空恢复设备名称', maxlength: 72 });
				input.value = r.alias || '';
				const save = btn('保存名称', async () => {
					if (writing) return;
					writing = save.disabled = true;
					try {
						const res = await rename(r.id, r.mac, r.alias || '', input.value.trim());
						if (!res.ok) return report(res.error || 'storage');
						writing = false;
						await update(true);
						message('已更新显示名称。', true);
					} catch (_) { report('storage'); }
					finally { writing = save.disabled = false; }
				}, 'cbi-button-save nx-primary');
				const editor = E('div', { 'class': 'nd-editor nx-tools', hidden: '' }, [input, save]);
				title.append(toggleName, editor);
			}
			const box = E('section', { 'class': 'nd-policy' }, [E('h4', {}, ['此设备分流'])]);
			if (p.issue || p.missing) box.append(small(reasons[p.missing ? 'missing' : p.issue] || '当前不可用'));
			if ((ro || !proxy.installed || (p.issue && p.choice === 'inherit' && p.route === 'follow'))) {
				box.append(E('strong', {}, [policyName(r, proxy)]));
			} else {
				const choices = E('select', { 'aria-label': '此设备分流' }, [E('option', { value: 'inherit' }, ['继承全局'])]);
				if (!p.issue || p.choice === 'direct') choices.append(E('option', { value: 'direct' }, ['直连']));
				for (const n of proxy.nodes) {
					if (p.issue && n.id !== p.choice) continue;
					choices.append(E('option', { value: n.id }, [(n.shunt ? '分流 · ' : '节点 · ') + n.label]));
				}
				if (p.missing && !Array.from(choices.options).some(o => o.value === p.choice)) choices.append(E('option', { value: p.choice, disabled: '' }, ['节点已失效']));
				choices.value = p.choice;
				const mode = E('select', { 'aria-label': '此设备代理模式' });
				for (const [value, text] of Object.entries(routeNames)) {
					if (!p.issue || value === p.route || value === 'follow')
						mode.append(E('option', { value }, [text]));
				}
				mode.value = p.route;
				const help = small('');
				const action = btn('应用策略', async () => {
					if (writing || (choices.value === p.choice && mode.value === p.route)) return;
					writing = choices.disabled = mode.disabled = action.disabled = true;
					try {
						const res = await change(r.id, r.mac, p.choice, choices.value, p.route, mode.value);
						if (!res.ok) { writing = choices.disabled = false; sync(); return report(res.error || 'changed'); }
						result = null;
						pending = r.id;
						report('running', true);
						await track();
					} catch (_) {
						writing = choices.disabled = false; sync();
						report('无法确认结果，请刷新。');
					}
				}, 'cbi-button-apply nx-primary');
				const restore = btn('恢复继承', () => { choices.value = 'inherit'; mode.value = 'follow'; sync(); }, 'cbi-button-reset');
				const hint = small('应用将重载 PassWall，现有连接可能短暂中断。');
				function sync() {
					const direct = choices.value === 'direct';
					if (direct) mode.value = 'follow';
					mode.disabled = direct;
					action.disabled = choices.value === p.choice && mode.value === p.route;
					restore.hidden = choices.value === 'inherit' && mode.value === 'follow';
					help.textContent = direct ? '所选出口为直连。' : mode.value === 'all'
						? '公网 TCP、UDP 全量代理。保留本地网络、系统 DNS 和屏蔽规则。分流节点只用其默认代理出口。代理停用或失效时阻止受管流量直连。'
						: mode.value === 'split' ? '按直连、代理和地域规则分流。选用分流节点时由该节点处理其余目标。'
						: '沿用全局分流设置和原有节点行为。';
					hint.hidden = action.disabled;
				}
				choices.onchange = mode.onchange = sync;
				sync();
				box.append(E('div', { 'class': 'nx-field' }, [nx.line('出口', choices), nx.line('代理模式', mode), help]), E('div', { 'class': 'nd-editor nx-actions' }, [action, restore]), hint);
			}
			if (p.inactive && !p.missing) box.append(small('已保存，尚未确认启用。'));
			box.append(feedback);
			if (proxy.installed) {
				const scope = small('按主 LAN 的 MAC 处理 IPv4、局部 FakeIP 和原生 IPv6。开启 IPv6 原生直连后，代理模式仅处理 IPv4 和局部 FakeIP。');
				scope.id = id + '-scope';
				for (const select of box.querySelectorAll('select')) select.setAttribute('aria-describedby', scope.id);
				box.append(scope);
			}
			const details = E('div', { 'class': 'nd-details' }, [addresses(r, data.now), connections(r), box]);
			if (r.ipv6) details.append(publicPanel(r, id));
			return E('div', { 'class': 'nd-body' }, [title, details]);
		}
		function draw() {
			if (!data?.ok) return message('read');
			const devices = data.devices || [], q = search.value.trim().toLowerCase();
			const rows = devices.filter(r => {
				const match = { all: true, online: r.state === 'online', wireless: !!r.links.length,
					wired: !r.links.length && !!r.ports.length, unknown: r.state !== 'online', custom: r.policy.choice !== 'inherit' || r.policy.route !== 'follow' || r.ipv6?.native, public6: r.ipv6?.enabled };
				const text = [r.name, r.alias, r.mac, r.network, ...r.ports, ...r.addresses.map(a => a.ip),
					...(r.ipv6?.addresses || []), ...(r.ipv6?.ports || []),
					...r.links.map(l => l.mac), policyName(r, data.proxy)].join(' ').toLowerCase();
				return match[select.value] && (!q || text.includes(q));
			});
			rows.sort((a,b) => Number(b.state === 'online') - Number(a.state === 'online') ||
				Number(b.mld) - Number(a.mld) || a.id.localeCompare(b.id));
			const total = devices.length + ' 条记录';
			count.replaceChildren(document.createTextNode(q || select.value !== 'all'
				? rows.length + ' 条匹配' : devices.filter(r => r.state === 'online').length + ' 台在线'), E('small', {}, [total]));
			note.textContent = [reasons[data.proxy.issue], data.errors?.length ? '未能读取 ' + data.errors.join('、') : '',
				'仅列出本机已有记录。静默且无记录的终端不可见。'].filter(Boolean).join(' ');
			tbody.replaceChildren();
			if (!rows.length) {
				tbody.append(E('tr', { 'class': 'tr' }, [E('td', { 'class': 'td', colspan: 4 }, [devices.length ? '没有匹配的设备' : '暂无可见设备'])]));
				return;
			}
			for (const [i,r] of rows.entries()) {
				const linked = unique(r.links.map(l => band(l.band))).join(' + ');
				const transport = linked || (r.ports.length ? r.ports[0] : '端口未知');
				const detail = E('tr', { 'class': 'tr nd-more', id: 'nd-more-' + i, hidden: '' });
				const td = E('td', { 'class': 'td', colspan: 4 });
				const reveal = E('div', { 'class': 'nd-content' });
				td.append(E('div', { 'class': 'nd-reveal' }, [reveal]));
				detail.append(td);
				const device = btn(nameOf(r), () => toggle(), 'nd-name');
				device.prepend(nx.icon('expand'));
				device.setAttribute('aria-label', nameOf(r));
				const policy = btn(policyName(r, data.proxy), () => toggle(true), 'nd-choice');
				policy.classList.toggle('nd-inherit', r.policy.choice === 'inherit');
				const stamp = E('small', { 'class': 'nd-sub nd-stamp' }, [
					E('span', { 'data-state': r.state }, [states[r.state]]), E('bdi', {}, [r.mac || 'MAC 未知'])
				]);
				const summaryRow = E('tr', { 'class': 'tr nd-summary' }, [
					E('td', { 'class': 'td' }, [device, stamp]),
					E('td', { 'class': 'td' }, [...summary(r), ...(r.ipv6?.enabled ? [small('公网 IPv6 · ' + publicStatus(r, data))] : [])]),
					E('td', { 'class': 'td' }, [E('span', {}, [transport]), small((r.mld ? 'MLO · ' : '') + (r.links.length ? r.links.length + ' 条链路' : r.network))]),
					E('td', { 'class': 'td' }, [policy, ...(r.policy.inactive ? [small('未确认启用')] : [])])
				]);
				function expand(value, animate = false) {
					for (const el of [device, policy]) {
						el.setAttribute('aria-expanded', String(value));
						el.setAttribute('aria-controls', detail.id);
					}
					summaryRow.classList.toggle('nd-open', value);
					detail.classList.toggle('nd-slide', animate);
					detail.hidden = !value;
					if (value) reveal.replaceChildren(rowDetails(r, detail.id));
				}
				function toggle(focus) {
					if (writing) return;
					if (open && open !== r.id) {
						open = r.id;
						draw();
					} else {
						open = open === r.id && !focus ? null : r.id;
						expand(!!open, !focus);
					}
					const panel = tbody.querySelector('.nd-more:not([hidden])');
					if (panel && !focus && !device.isConnected)
						panel.previousElementSibling.querySelector('.nd-name').focus();
					if (focus && panel) {
						const target = panel.querySelector('.nd-policy select') || panel.querySelector('.nd-policy');
						if (target.tagName !== 'SELECT') target.tabIndex = -1;
						target.focus({ preventScroll: true });
						target.scrollIntoView({ block: 'nearest' });
					}
				}
				expand(open === r.id);
				tbody.append(summaryRow, detail);
			}
		}
		async function update(force) {
			if (loading || writing || document.hidden || (!force && open)) return;
			loading = refresh.disabled = true;
			try {
				const next = await list();
				if (!next.ok) return message('read');
				if (!force && open) return;
				data = next;
				lastFresh = Date.now();
				draw();
			} catch (_) { message('read'); }
			finally { loading = refresh.disabled = false; }
		}
		async function track() {
			writing = true;
			try {
				for (let i = 0; i < 80; i++) {
					if (document.hidden) return;
					const res = await progress();
					if (res.phase !== 'running') {
						const code = res.phase === 'idle' ? '请刷新确认结果。' : res.phase;
						const ok = ['applied','saved'].includes(res.phase);
						result = { id: pending, code, ok };
						if (!pending || pending !== open) message(code, ok);
						pending = null;
						writing = false;
						await update(true);
						const target = tbody.querySelector('.nd-more:not([hidden]) .nd-result:not(:empty)');
						if (target) target.scrollIntoView({ block: 'nearest' });
						return;
					}
					await new Promise(resolve => setTimeout(resolve, 1200));
				}
				message('应用仍在进行，请稍后刷新确认。');
			} catch (_) { message('无法确认结果，请刷新。'); }
			finally { writing = false; }
		}
		search.oninput = select.onchange = () => { open = null; draw(); };
		root.append(nx.title(count, [refresh]), E('section', { 'class': 'nx-section nd-list' }, [
			E('div', { 'class': 'nd-tools nx-tools' }, [search, select, info]), table, note
		]));
		draw();
		if (data.phase === 'running') { pending = true; track(); }
		document.addEventListener('visibilitychange', () => {
			if (!document.hidden && pending && !writing && root.isConnected) track();
		});
		poll.add(() => Date.now() - lastFresh > 15000 ? update(false) : null, 20);
		return Promise.all([nx.ready, styles]).then(() => root);
	},
	handleSaveApply: null, handleSave: null, handleReset: null
});
