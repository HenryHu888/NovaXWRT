'use strict';
'require view';
'require form';
'require rpc';
'require uci';
'require novax as nx';

const t = nx.t;
const method = (method, params) => rpc.declare({ object: 'luci.v6dns_policy', method, params: params || [], expect: {} });
const read = method('status'), apply = method('apply'), flush = method('flush'), dig = method('dig_test', ['domain']);

return view.extend({
	load() { return Promise.all([uci.load('v6dns_policy'), read()]); },

	async render(data) {
		const map = new form.Map('v6dns_policy', t('IPv6 与 DNS', 'IPv6 and DNS'));
		const s = map.section(form.NamedSection, 'global', 'global', t('局域网策略', 'LAN policy'));
		for (const [id, label] of [
			['enabled', t('管理本地 DNS', 'Manage local DNS')],
			['hijack_dns53', t('接管 DNS 请求（53）', 'Redirect DNS (53)')],
			['block_dot853', t('阻止外部 DoT（853）', 'Block external DoT (853)')]
		]) {
			const o = s.option(form.Flag, id, label);
			o.default = '1';
			o.rmempty = false;
			if (id !== 'enabled') o.depends('enabled', '1');
		}
		const profile = s.option(form.ListValue, 'doh_profile', t('上游 DNS 策略', 'Upstream DNS policy'),
			t('K 优先使用 WAN 的 IPv4 DNS，IPv4 不可用时才使用 WAN6 的 IPv6 DNS。支持单栈。启用 PassWall、国内直连和 GFWList 后，运营商能看到符合条件的国内普通 A 查询。全部失败或合计等待 60 毫秒后改查国内 DoH。代理线路仍使用 DoH。',
				'K uses WAN IPv4 DNS first and tries WAN6 IPv6 DNS only if IPv4 is unavailable. Single-stack links work too. With PassWall, direct domestic routing and GFWList, the ISP can see eligible domestic A queries. All ISP attempts share a 60 ms limit before domestic DoH fallback. Proxy DNS stays encrypted.'));
		profile.value('isp_first', t('K（默认）· 国内 IPv4 优先，代理加密', 'K (default) · IPv4-first ISP DNS, proxy DoH'));
		profile.value('standard', t('A · 全加密 DoH', 'A · DoH only'));
		profile.value('adaptive', t('I · 全加密 DoH，代理自适应', 'I · DoH only, adaptive backup'));
		// Preserve advanced profiles configured by UCI when saving other settings.
		const saved = uci.get('v6dns_policy', 'global', 'doh_profile');
		if (['keepalive', 'fixed', 'fixed_alt', 'adaptive_alt', 'adaptive_hot'].includes(saved))
			profile.value(saved, t('自定义', 'Advanced') + ' · ' + saved);
		profile.default = 'isp_first';
		profile.rmempty = false;
		profile.retain = true;
		profile.depends('enabled', '1');
		const status = E('div', { 'class': 'nx-services' }), sets = E('div', { 'class': 'nx-sets' });
		const notice = E('p', { 'class': 'nx-notice', role: 'status' });
		function draw(st) {
			status.replaceChildren(nx.facts([
				[t('公网 IPv6', 'Public IPv6'), st.prefix || t('无可用 LAN 前缀', 'No LAN prefix')],
				[t('PD 前缀', 'Delegated prefix'), st.pd || t('未获取', 'Unavailable')],
				[t('定向 RA', 'Unicast RA'), st.ra ? t('运行中', 'Active') : t('未就绪', 'Not ready')],
				['FakeIP', st.fake_ready ? t('已就绪', 'Ready') : (st.fake_needed ? t('未就绪', 'Not ready') : t('按需启用', 'On demand'))],
				['MosDNS', st.mosdns_running && st.mosdns_listening ? t('运行中', 'Active') + ' · ' + st.mosdns_port : t('未就绪', 'Not ready')],
				['PassWall', st.passwall_socks_active ? 'SOCKS5 · ' + st.passwall_socks_port : (st.passwall_required ? t('等待代理，暂停外部解析', 'Waiting for proxy') : t('直连 DoH', 'Direct DoH'))],
				[t('上次应用', 'Last apply'), st.last_apply || '—']
			]));
			function list(name, values) {
				return E('details', {}, [
					E('summary', {}, [name + ' (' + (values?.count || 0) + ')']),
					E('pre', {}, [(values?.entries || []).join('\n') || t('暂无记录', 'Empty')])
				]);
			}
			sets.replaceChildren(list(t('静态允许列表', 'Static allowlist'), st.static_set), list(t('动态允许列表', 'Dynamic allowlist'), st.dyn_set));
		}
		draw(data[1]);
		const action = (label, run) => nx.button(label, async ev => {
			const btn = ev.currentTarget;
			btn.disabled = true;
			try {
				const res = await run();
				if (!res?.ok) throw new Error();
				draw(await read());
				nx.report(notice, t('操作完成', 'Done'));
			} catch (_) { nx.report(notice, t('操作失败，请检查服务状态。', 'Check the service and try again.'), true); }
			finally { btn.disabled = false; }
		});
		const query = nx.input('domain', '', 'text', 'example.org');
		query.setAttribute('aria-label', t('测试域名', 'Test domain'));
		query.addEventListener('input', () => {
			if (query.hasAttribute('aria-invalid')) nx.report(notice, '');
			query.removeAttribute('aria-invalid');
		});
		const out = E('pre', { hidden: '', 'aria-live': 'polite' });
		const test = nx.button(t('测试解析', 'Test DNS'), async () => {
			const domain = query.value.trim();
			if (!domain || !/^[a-z0-9._-]{1,253}$/i.test(domain)) {
				query.setAttribute('aria-invalid', 'true');
				query.focus();
				return nx.report(notice, t('请输入有效域名。', 'Enter a domain.'), true);
			}
			nx.report(notice, '');
			test.disabled = true;
			out.hidden = false;
			out.textContent = t('查询中…', 'Querying…');
			try {
				const r = await dig(domain);
				if (!r.ok) throw new Error();
				const lines = [];
				for (const [name, result] of [['dnsmasq', r.port53], ['MosDNS', r.port5335]])
					for (const type of ['A','AAAA'])
						lines.push(name + '  ' + type + '   ' + (result?.[type]?.join(', ') || '—'));
				for (const h of (r.fw_hits || []))
					lines.push(h.ip6 + '  ' + (h.in_static ? t('静态命中', 'Static match') : '—') + '  ' +
						(h.in_dyn ? t('动态命中', 'Dynamic match') + ' ' + h.clients.join(', ') : '—'));
				out.textContent = lines.join('\n');
			} catch (_) { out.textContent = t('查询失败', 'Query failed'); }
			finally { test.disabled = false; }
		}, true);
		return nx.page('dns', [await map.render(),
			E('div', { 'class': 'nx-summary' }, [
				nx.section(t('运行状态', 'Status'), [status, sets], [], 'resolver'),
				nx.section(t('诊断', 'Diagnostics'), [E('div', { 'class': 'nx-tools' }, [query, test]), out, notice,
					E('details', {}, [E('summary', {}, [t('维护', 'Maintenance')]),
						E('div', { 'class': 'nx-actions' }, [action(t('重载策略', 'Reload policies'), apply), action(t('清空缓存并重建动态列表', 'Flush cache and rebuild dynamic list'), flush)])])
				])
			])
		]);
	}
});
