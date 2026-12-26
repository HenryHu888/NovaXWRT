'use strict';
'require view';
'require rpc';
'require poll';
'require novax as nx';

const t = nx.t;
const names = ['enabled','mode','start_temp','mid_temp','wall_temp','critical_temp','hysteresis',
	'start_percent','mid_percent','max_percent','manual_percent','poll_interval'];
const read = rpc.declare({ object: 'luci.novax_fanctrl', method: 'status', expect: {} });
const write = rpc.declare({ object: 'luci.novax_fanctrl', method: 'set_config', params: names, expect: {} });

return view.extend({
	load() { return read(); },
	render(initial) {
		const cfg = initial.config;
		const f = {}, metrics = E('div', { 'class': 'nx-readings' });
		const note = E('p', { 'class': 'nx-notice', role: 'status' });
		const error = () => nx.report(note, t('读取失败，请重试。', 'Could not refresh. Try again.'), true);
		function show(s) {
			const temp = n => Number.isFinite(n) ? n + ' °C' : '—';
			const statuses = {
				manual: t('手动', 'Manual'), auto: t('自动', 'Automatic'), disabled: t('未启用', 'Disabled'),
				stopped: t('控制服务已停止', 'Controller stopped'), unsupported: t('未检测到风扇', 'No fan detected'),
				pwm_error: t('风扇控制失败，请检查散热', 'Fan control failed, check cooling'),
				safe_stall: t('转速持续为零，已请求全速', 'Zero RPM, full power requested'),
				safe_sensor_error: t('传感器异常，全速运行', 'Sensor error, full speed'),
				safe_critical: t('高温保护，全速运行', 'Thermal protection, full speed')
			};
			const rpm = Number.isFinite(s.rpm) ? s.rpm + ' RPM' : '—';
			const duty = Number.isFinite(s.pwm_percent) ? s.pwm_percent + '%' : '—';
			const target = Number.isFinite(s.target_percent) ? s.target_percent + '%' : '—';
			metrics.classList.toggle('nx-critical', /^(safe_|pwm_error|stopped)/.test(s.status));
			metrics.replaceChildren(nx.facts([
				[t('状态', 'Status'), statuses[s.status] || s.status || '—'],
				[t('风扇转速', 'Fan speed'), rpm],
				[t('实际 / 设定', 'PWM / target'), duty + ' / ' + target],
			]), Number.isFinite(s.pwm_percent)
				? E('progress', { max: 100, value: s.pwm_percent, 'aria-label': t('实际占空比', 'Current duty cycle') })
				: '', nx.facts([
				['CPU', temp(s.cpu_temp)], [t('无线芯片', 'Wireless'), temp(s.wifi_temp)],
				[t('以太网 PHY', 'Ethernet PHY'), temp(s.phy_temp)]
			]));
		}
		show(initial);
		function numeric(id, name, min, max) {
			const el = f[id] = nx.input(id, cfg[id], 'number');
			el.min = min;
			el.max = max;
			el.required = true;
			return nx.line(name, el);
		}
		f.enabled = nx.input('enabled', cfg.enabled, 'checkbox');
		f.mode = nx.select('mode', [['auto', t('自动曲线', 'Automatic')], ['manual', t('手动', 'Manual')]], cfg.mode);
		const manual = f.manual_percent = nx.input('manual_percent', cfg.manual_percent, 'range');
		const readout = E('output', { 'for': manual.id });
		const presets = [0,30,60,100].map(n => nx.button(n + '%', () => { manual.value = n; manual.oninput(); }));
		manual.oninput = () => { readout.textContent = manual.value + '%'; };
		manual.oninput();
		const slider = E('div', { 'class': 'nx-slider' }, [nx.line(t('占空比', 'Duty cycle'), manual), E('div', { 'class': 'nx-actions' }, [readout, ...presets])]);
		const curve = E('div', { 'class': 'nx-curve' }, [
			numeric('start_temp', t('起转温度 °C', 'Start °C'), 35, 80),
			numeric('mid_temp', t('中段温度 °C', 'Midpoint °C'), 40, 90),
			numeric('wall_temp', t('最高转速温度 °C', 'Maximum °C'), 45, 95)
		]);
		const more = E('details', {}, [
			E('summary', {}, [t('高级设置', 'Advanced')]),
			numeric('start_percent', t('起转占空比 %', 'Start duty %'), 5, 100),
			numeric('mid_percent', t('中段占空比 %', 'Middle duty %'), 10, 100),
			numeric('max_percent', t('占空比上限 %', 'Maximum duty %'), 20, 100),
			numeric('critical_temp', t('保护温度 °C', 'Safety override °C'), 55, 105),
			numeric('hysteresis', t('回差 °C', 'Hysteresis °C'), 1, 10),
			numeric('poll_interval', t('采样间隔（秒）', 'Sample interval (s)'), 1, 30)
		]);
		function toggle() {
			slider.hidden = f.mode.value !== 'manual' || !f.enabled.checked;
			curve.hidden = f.mode.value !== 'auto' || !f.enabled.checked;
			more.hidden = !f.enabled.checked;
			f.mode.disabled = !f.enabled.checked;
		}
		f.mode.onchange = f.enabled.onchange = toggle;
		toggle();
		const save = nx.button(t('保存并应用', 'Save and apply'), async () => {
			const v = id => Number(f[id].value);
			const invalid = Object.values(f).find(el => !el.checkValidity());
			if (invalid || v('start_temp') + 3 > v('mid_temp') || v('mid_temp') + 3 > v('wall_temp') ||
			    v('wall_temp') + 3 > v('critical_temp') || v('start_percent') > v('mid_percent') || v('mid_percent') > v('max_percent')) {
				more.open = true;
				if (invalid) invalid.reportValidity();
				return nx.report(note, t('请检查取值。各温度至少相隔 3 °C，占空比应递增。', 'Check ranges, 3 °C temperature steps and increasing duty.'), true);
			}
			save.disabled = true;
			try {
				const result = await write(...names.map(id => id === 'enabled' ? f.enabled.checked : id === 'mode' ? f.mode.value : v(id)));
				if (!result.ok) throw new Error();
				show(await read());
				nx.report(note, t('已保存', 'Saved'));
			} catch (_) { nx.report(note, t('保存失败，请重试。', 'Save failed. Try again.'), true); }
			finally { save.disabled = false; }
		}, true);
		// LuCI may run a poll synchronously when the view is created.
		poll.add(() => {
			if (!document.hidden && !save.disabled) return read().then(show).catch(error);
		}, 15);
		return nx.page('fan', [
			nx.title(t('风扇控制', 'Fan control'), [nx.button(t('刷新', 'Refresh'), () => read().then(show).catch(error))]),
			E('div', { 'class': 'nx-summary' }, [
				nx.section(t('运行状态', 'Status'), [metrics], [], 'telemetry'),
				nx.section(t('控制策略', 'Control'), [
					nx.line(t('启用控制', 'Enable'), f.enabled), nx.line(t('模式', 'Mode'), f.mode),
					curve, slider, more, note, E('div', { 'class': 'nx-actions nx-submit' }, [save])
				])
			])
		]);
	},
	handleSaveApply: null, handleSave: null, handleReset: null
});
