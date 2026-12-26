'use strict';
'require view';
'require rpc';
'require poll';
'require novax as nx';

const t = nx.t;
const snapshot = rpc.declare({ object: 'luci.onboarding', method: 'overview', params: ['ppe'], expect: {} });
const bytes = n => Math.round(n / 1048576) + ' MiB';

function duration(seconds) {
	const mins = Math.floor(seconds / 60);
	return Math.floor(mins / 1440) + t(' 天 ', 'd ') + Math.floor(mins % 1440 / 60) +
		t(' 小时 ', 'h ') + mins % 60 + t(' 分钟', 'm');
}

function meter(pc) {
	if (!Number.isFinite(pc)) return '—';
	const value = Math.max(0, Math.min(100, pc));
	return E('span', { 'class': 'nx-meter' }, [
		value.toFixed(1) + '%', E('progress', { value, max: 100, 'aria-label': value.toFixed(1) + '%' })
	]);
}

function flag(value, up, down) {
	return E('span', { 'class': 'nx-state' + (value ? '' : ' down') }, [ nx.icon(value ? 'check' : 'down'), value ? up : down ]);
}

return view.extend({
	load() { return snapshot(false); },

	render(data) {
		const area = E('div', { 'class': 'nx-summary' });
		const message = E('p', { 'class': 'nx-muted', role: 'status' });
		const refresh = nx.button(t('刷新', 'Refresh'), () => update(true));
		const ppe = nx.button(t('读取计数', 'Read counters'), () => update(true, true));
		let previous, pending = false;
		function draw(s) {
			const mem = s.memory || {};
			const used = mem.total - (mem.available ?? mem.free);
			const delta = previous ? s.total - previous.total : 0;
			const cpu = delta > 0 ? (s.busy - previous.busy) * 100 / delta : NaN;
			previous = s;
			const connected = t('已连接', 'Connected'), down = t('未连接', 'Disconnected');
			const resources = [
				[ t('CPU 使用率', 'CPU usage'), meter(cpu) ],
				[ t('内存使用率', 'Memory usage'), meter(used * 100 / mem.total) ],
				[ t('已用内存', 'Used memory'), mem.total ? bytes(used) + ' / ' + bytes(mem.total) : '—' ],
				[ t('平均负载', 'Load average'), (s.load || []).map(x => (x / 65536).toFixed(2)).join('  ·  ') ]
			];
			if (s.frequency) resources.push([ t('CPU 频率', 'CPU frequency'), (s.frequency / 1000) + ' MHz' ]);
			const services = [
				[ t('DNS 策略', 'DNS policy'), s.dns ? t('运行中', 'Active') : t('未就绪', 'Not ready') ],
				[ t('解析路径', 'DNS path'), !s.dns ? '—' : s.proxy ? t('分流', 'Split DNS') :
					s.proxy_required ? t('等待代理', 'Waiting for proxy') : t('直连', 'Direct') ],
				[ t('连接跟踪', 'Tracked flows'), String(s.connections ?? '—') ]
			];
			if (s.has_ppe) services.push([t('硬件绑定数', 'Bound flows'), ppe]);
			area.replaceChildren(
				nx.section(t('网络', 'Network'), [nx.facts([
					[ 'IPv4', flag(s.wan, connected, down) ],
					[ 'IPv6', flag(s.ipv6, connected, down) ],
					[ t('接入方式', 'Uplink'), s.protocol?.toUpperCase() || '—' ],
					[ t('DHCP 租约', 'DHCP leases'), String(s.leases ?? '—') ]
				])], [nx.link(t('查看租约', 'Leases'), 'admin/network/dhcp')], 'uplink'),
				nx.section(t('系统资源', 'Resources'), [nx.facts(resources)], [
					nx.link(t('进程', 'Processes'), 'admin/status/processes')
				], 'resources'),
				nx.section(t('转发与解析', 'Forwarding and DNS'), [nx.facts(services)], [
					nx.link(t('管理策略', 'Policies'), 'admin/network/v6dns_policy')
				], 'forwarding'),
				nx.section(t('设备', 'Device'), [nx.facts([
					[ t('型号', 'Model'), s.model ],
					[ t('固件', 'Firmware'), s.release || '—' ],
					[ t('内核', 'Kernel'), s.kernel ],
					[ t('运行时间', 'Uptime'), duration(s.uptime || 0) ]
				])], [E('a', { href: L.url('admin/status/overview') + '?details=1' }, [ t('完整状态', 'Full status') ])], 'identity')
			);
			message.textContent = t('更新于 ', 'Updated ') + new Date().toLocaleTimeString();
		}
		async function update(force, counters = false) {
			if (pending || (!force && document.hidden)) return;
			pending = refresh.disabled = ppe.disabled = true;
			try {
				const s = await snapshot(counters);
				if (counters) {
					ppe.textContent = (s.ppe?.join(' · ') || '—') + '  ↻';
					ppe.title = t('采样于 ', 'Sampled at ') + new Date().toLocaleTimeString();
				}
				draw(s);
			}
			catch (_) { message.textContent = t('刷新失败，保留上次数据', 'Refresh failed. Showing previous data.'); }
			finally { pending = refresh.disabled = ppe.disabled = false; }
		}
		const actions = [nx.link(t('网络接口', 'Interfaces'), 'admin/network/network', 'network')];
		if (data.wifi) actions.push(nx.link(t('无线设置', 'Wireless'), 'admin/network/wireless', 'wifi'));
		actions.push(nx.link(t('防火墙', 'Firewall'), 'admin/network/firewall', 'shield'));
		if (data.fan) actions.push(nx.link(t('风扇控制', 'Fan control'), 'admin/system/fanctrl', 'fan'));
		draw(data);
		poll.add(() => update(false), 15);
		return nx.page('home', [
			nx.title('XWRT', [message, refresh, nx.link(t('快速设置', 'Quick setup'), 'admin/system/onboarding')]),
			E('nav', { 'class': 'nx-launch', 'aria-label': t('常用设置', 'Shortcuts') }, actions), area
		]);
	},
	handleSaveApply: null, handleSave: null, handleReset: null
});
