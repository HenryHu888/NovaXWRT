'use strict';
'require view';
'require rpc';
'require poll';
'require ui';

const callStatus = rpc.declare({
	object: 'luci.novax_fanctrl',
	method: 'status',
	expect: {}
});

const callSetConfig = rpc.declare({
	object: 'luci.novax_fanctrl',
	method: 'set_config',
	params: [
		'enabled', 'mode', 'start_temp', 'mid_temp', 'wall_temp',
		'critical_temp', 'hysteresis', 'start_percent', 'mid_percent',
		'max_percent', 'manual_percent', 'poll_interval'
	],
	expect: {}
});

function tempTone(val) {
	if (val == null) return 'muted';
	if (val >= 76) return 'err';
	if (val >= 65) return 'warn';
	return 'ok';
}

function fmtTemp(val) {
	return (val != null) ? ('%d °C'.format(val)) : '--';
}

const STYLE_CSS = `
.nxfc-wrap { max-width: 980px; display: flex; flex-direction: column; gap: 1rem; }
.nxfc-head { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: .75rem; }
.nxfc-title { margin: 0; font-size: 1.35rem; font-weight: 700; color: var(--text, inherit); }
.nxfc-sub { margin: .25rem 0 0; font-size: .84rem; color: var(--text-2, #6b7280); }
.nxfc-badge { display: inline-flex; align-items: center; gap: .4rem; padding: .3rem .75rem; border-radius: 999px; font-size: .78rem; font-weight: 600; background: var(--s3, #f1f3f5); color: var(--text-2, #4b5563); border: 1px solid var(--line, #d6dade); }
.nxfc-badge.ok { background: var(--ok-soft, rgba(11,127,108,.12)); color: var(--ok-text, #0a7262); border-color: transparent; }
.nxfc-badge.warn { background: var(--warn-soft, rgba(214,138,0,.15)); color: var(--warn-text, #875000); border-color: transparent; }
.nxfc-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(195px, 1fr)); gap: .85rem; }
.nxfc-metric { background: var(--s2, #fff); border: 1px solid var(--line, #d6dade); border-radius: var(--r-lg, 10px); padding: 1rem 1.1rem; display: flex; flex-direction: column; gap: .35rem; }
.nxfc-metric-label { font-size: .76rem; color: var(--text-2, #6b7280); font-weight: 500; letter-spacing: .01em; }
.nxfc-metric-val { font-size: 1.6rem; font-weight: 700; font-family: var(--mono, monospace); line-height: 1.2; color: var(--text, inherit); }
.nxfc-metric-val.ok { color: var(--ok-text, #0b7f6c); }
.nxfc-metric-val.warn { color: var(--warn-text, #9a5b00); }
.nxfc-metric-val.err { color: var(--err-text, #c42b2b); }
.nxfc-metric-val.muted { color: var(--text-3, #9ca3af); }
.nxfc-metric-foot { font-size: .75rem; color: var(--text-3, #6b7280); }
.nxfc-bar { height: 6px; border-radius: 999px; background: var(--s3, #e5e7eb); overflow: hidden; margin-top: .25rem; }
.nxfc-bar-fill { height: 100%; border-radius: 999px; background: var(--accent-line, #8db20f); transition: width .25s ease; }
.nxfc-card { background: var(--s2, #fff); border: 1px solid var(--line, #d6dade); border-radius: var(--r-lg, 10px); padding: 1.2rem 1.25rem; display: flex; flex-direction: column; gap: 1rem; }
.nxfc-card-head { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: .75rem; border-bottom: 1px solid var(--line, #e5e7eb); padding-bottom: .75rem; }
.nxfc-card-title { font-size: 1rem; font-weight: 600; margin: 0; color: var(--text, inherit); }
.nxfc-seg { display: inline-flex; background: var(--seg-bg, var(--s3, #eef0f3)); padding: 3px; border-radius: var(--r, 8px); gap: 3px; }
.nxfc-seg-btn { border: none; background: transparent; color: var(--text-2, #4b5563); padding: .45rem .95rem; border-radius: calc(var(--r, 8px) - 2px); font-size: .84rem; font-weight: 600; cursor: pointer; transition: all .15s ease; }
.nxfc-seg-btn.active { background: var(--seg-on, var(--s2, #fff)); color: var(--text, #111); box-shadow: var(--seg-on-ring, inset 0 0 0 1px #8db20f); }
.nxfc-curve-pills { display: flex; flex-wrap: wrap; gap: .5rem; }
.nxfc-pill { padding: .35rem .7rem; border-radius: var(--r, 6px); background: var(--s3, #f3f4f6); font-size: .8rem; font-family: var(--mono, monospace); color: var(--text, inherit); }
.nxfc-form-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: .85rem; }
.nxfc-field { display: flex; flex-direction: column; gap: .3rem; }
.nxfc-field label { font-size: .78rem; font-weight: 500; color: var(--text-2, #4b5563); }
.nxfc-field input[type="number"] { width: 100%; box-sizing: border-box; }
.nxfc-slider-row { display: flex; align-items: center; gap: 1rem; flex-wrap: wrap; }
.nxfc-slider-row input[type="range"] { flex: 1 1 220px; accent-color: var(--accent-line, #8db20f); }
.nxfc-slider-val { min-width: 4.5rem; text-align: right; font-family: var(--mono, monospace); font-size: 1.25rem; font-weight: 700; }
.nxfc-presets { display: flex; flex-wrap: wrap; gap: .5rem; }
.nxfc-foot { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: .75rem; padding-top: .5rem; border-top: 1px solid var(--line, #e5e7eb); }
.nxfc-note { font-size: .78rem; color: var(--text-2, #6b7280); }
.nxfc-toggle { display: inline-flex; align-items: center; gap: .5rem; font-size: .86rem; font-weight: 500; cursor: pointer; }
`;

return view.extend({
	load: function() {
		return callStatus();
	},

	render: function(initial) {
		const data = initial || {};
		const cfg = Object.assign({
			enabled: true,
			mode: 'auto',
			start_temp: 55,
			mid_temp: 65,
			wall_temp: 76,
			critical_temp: 85,
			hysteresis: 3,
			start_percent: 20,
			mid_percent: 45,
			max_percent: 100,
			manual_percent: 40,
			poll_interval: 2
		}, data.config || {});

		let currentMode = (cfg.mode === 'manual') ? 'manual' : 'auto';

		const refs = {};

		refs.statusBadge = E('span', { 'class': 'nxfc-badge' });
		refs.cpuVal = E('div', { 'class': 'nxfc-metric-val' });
		refs.wifiVal = E('div', { 'class': 'nxfc-metric-val' });
		refs.phyVal = E('div', { 'class': 'nxfc-metric-val' });
		refs.pwmVal = E('div', { 'class': 'nxfc-metric-val' });
		refs.pwmFoot = E('div', { 'class': 'nxfc-metric-foot' });
		refs.pwmFill = E('div', { 'class': 'nxfc-bar-fill', 'style': 'width:0%' });

		const updateMetrics = function(st) {
			if (!st) return;
			const running = !!st.running;
			refs.statusBadge.className = 'nxfc-badge ' + (running ? 'ok' : 'warn');
			refs.statusBadge.textContent = running
				? (_('Running') + ' · ' + (st.mode === 'manual' ? _('Manual') : _('Silent Curve')))
				: _('Stopped');

			refs.cpuVal.className = 'nxfc-metric-val ' + tempTone(st.cpu_temp);
			refs.cpuVal.textContent = fmtTemp(st.cpu_temp);

			refs.wifiVal.className = 'nxfc-metric-val ' + tempTone(st.wifi_temp);
			refs.wifiVal.textContent = fmtTemp(st.wifi_temp);

			refs.phyVal.className = 'nxfc-metric-val ' + tempTone(st.phy_temp);
			refs.phyVal.textContent = fmtTemp(st.phy_temp);

			const pct = Number(st.pwm_percent || 0);
			refs.pwmVal.textContent = '%d%%'.format(pct);
			refs.pwmFill.style.width = '%d%%'.format(Math.max(0, Math.min(100, pct)));
			refs.pwmFoot.textContent = (st.rpm && st.rpm > 0)
				? ('%d RPM · %s %d%%'.format(st.rpm, _('Target'), Number(st.target_percent || pct)))
				: (pct === 0 ? _('Silent Stop (0%)') : ('%s %d%%'.format(_('Target Duty'), Number(st.target_percent || pct))));
		};

		updateMetrics(data);

		const enableCheckbox = E('input', {
			'type': 'checkbox',
			'checked': cfg.enabled ? 'checked' : null
		});

		const inputs = {};
		const numField = function(key, label, val, min, max) {
			const inp = E('input', {
				'type': 'number',
				'min': String(min),
				'max': String(max),
				'value': String(val)
			});
			inputs[key] = inp;
			return E('div', { 'class': 'nxfc-field' }, [
				E('label', {}, [ label ]),
				inp
			]);
		};

		const curveSummary = E('div', { 'class': 'nxfc-curve-pills' });
		const refreshCurveSummary = function() {
			const st = Number(inputs.start_temp.value) || 55;
			const hy = Number(inputs.hysteresis.value) || 3;
			const mt = Number(inputs.mid_temp.value) || 65;
			const wt = Number(inputs.wall_temp.value) || 76;
			const sp = Number(inputs.start_percent.value) || 20;
			const mp = Number(inputs.mid_percent.value) || 45;
			const mx = Number(inputs.max_percent.value) || 100;
			curveSummary.innerHTML = '';
			[
				'<%d°C → 0%%'.format(st - hy),
				'%d°C → %d%%'.format(st, sp),
				'%d°C → %d%%'.format(mt, mp),
				'%d°C+ → %d%%'.format(wt, mx)
			].forEach(function(txt) {
				curveSummary.appendChild(E('span', { 'class': 'nxfc-pill' }, [ txt ]));
			});
		};

		const autoPane = E('div', { 'style': 'display:flex;flex-direction:column;gap:.9rem;' }, [
			curveSummary,
			E('div', { 'class': 'nxfc-form-grid' }, [
				numField('start_temp', _('Start Temp (°C)'), cfg.start_temp, 35, 80),
				numField('mid_temp', _('Mid Temp (°C)'), cfg.mid_temp, 40, 90),
				numField('wall_temp', _('Full Speed Temp (°C)'), cfg.wall_temp, 45, 95),
				numField('hysteresis', _('Hysteresis (°C)'), cfg.hysteresis, 1, 10),
				numField('start_percent', _('Start Duty (%)'), cfg.start_percent, 5, 100),
				numField('mid_percent', _('Mid Duty (%)'), cfg.mid_percent, 10, 100),
				numField('max_percent', _('Max Duty (%)'), cfg.max_percent, 20, 100),
				numField('critical_temp', _('Safety Override (°C)'), cfg.critical_temp, 55, 105)
			])
		]);

		Object.keys(inputs).forEach(function(k) {
			inputs[k].addEventListener('input', refreshCurveSummary);
		});
		refreshCurveSummary();

		const manualValLabel = E('span', { 'class': 'nxfc-slider-val' }, [ '%d%%'.format(cfg.manual_percent) ]);
		const manualSlider = E('input', {
			'type': 'range',
			'min': '0',
			'max': '100',
			'step': '5',
			'value': String(cfg.manual_percent),
			'input': function(ev) {
				manualValLabel.textContent = '%d%%'.format(Number(ev.target.value));
			}
		});

		const presetBtn = function(label, pct) {
			return E('button', {
				'type': 'button',
				'class': 'btn cbi-button',
				'click': function() {
					manualSlider.value = String(pct);
					manualValLabel.textContent = '%d%%'.format(pct);
				}
			}, [ label ]);
		};

		const manualPane = E('div', { 'style': 'display:flex;flex-direction:column;gap:.9rem;' }, [
			E('div', { 'class': 'nxfc-slider-row' }, [
				E('span', { 'style': 'font-size:.86rem;font-weight:500;' }, [ _('Fixed Fan Speed') ]),
				manualSlider,
				manualValLabel
			]),
			E('div', { 'class': 'nxfc-presets' }, [
				presetBtn(_('Silent 0%'), 0),
				presetBtn(_('Low 30%'), 30),
				presetBtn(_('Medium 60%'), 60),
				presetBtn(_('Full 100%'), 100)
			])
		]);

		const btnAuto = E('button', { 'type': 'button', 'class': 'nxfc-seg-btn' }, [ _('Silent Smart Curve') ]);
		const btnManual = E('button', { 'type': 'button', 'class': 'nxfc-seg-btn' }, [ _('Manual Fixed Speed') ]);

		const syncModeUI = function() {
			btnAuto.classList.toggle('active', currentMode === 'auto');
			btnManual.classList.toggle('active', currentMode === 'manual');
			autoPane.style.display = (currentMode === 'auto') ? 'flex' : 'none';
			manualPane.style.display = (currentMode === 'manual') ? 'flex' : 'none';
		};

		btnAuto.addEventListener('click', function() { currentMode = 'auto'; syncModeUI(); });
		btnManual.addEventListener('click', function() { currentMode = 'manual'; syncModeUI(); });
		syncModeUI();

		const saveBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-apply',
			'click': function() {
				saveBtn.disabled = true;
				callSetConfig(
					enableCheckbox.checked,
					currentMode,
					Number(inputs.start_temp.value) || 55,
					Number(inputs.mid_temp.value) || 65,
					Number(inputs.wall_temp.value) || 76,
					Number(inputs.critical_temp.value) || 85,
					Number(inputs.hysteresis.value) || 3,
					Number(inputs.start_percent.value) || 20,
					Number(inputs.mid_percent.value) || 45,
					Number(inputs.max_percent.value) || 100,
					Number(manualSlider.value) || 0,
					cfg.poll_interval || 2
				).then(function() {
					ui.addNotification(null, E('p', {}, [ _('Fan control settings saved and applied.') ]), 'info');
					return callStatus().then(updateMetrics);
				}).catch(function(err) {
					ui.addNotification(null, E('p', {}, [ _('Failed to apply settings: ') + (err && err.message ? err.message : String(err)) ]), 'error');
				}).finally(function() {
					saveBtn.disabled = false;
				});
			}
		}, [ _('Save & Apply') ]);

		poll.add(function() {
			return callStatus().then(updateMetrics).catch(function() {});
		}, 3);

		return E('div', { 'class': 'nxfc-wrap' }, [
			E('style', {}, [ STYLE_CSS ]),
			E('div', { 'class': 'nxfc-head' }, [
				E('div', {}, [
					E('h2', { 'class': 'nxfc-title' }, [ _('Fan Control') ]),
					E('p', { 'class': 'nxfc-sub' }, [ _('Monitors CPU, Wi-Fi 7, and 2.5G PHY temperatures simultaneously while preserving kernel 117°C hardware thermal throttle protection.') ])
				]),
				refs.statusBadge
			]),
			E('div', { 'class': 'nxfc-grid' }, [
				E('div', { 'class': 'nxfc-metric' }, [
					E('div', { 'class': 'nxfc-metric-label' }, [ _('CPU Temperature') ]),
					refs.cpuVal,
					E('div', { 'class': 'nxfc-metric-foot' }, [ _('MT7987A SoC') ])
				]),
				E('div', { 'class': 'nxfc-metric' }, [
					E('div', { 'class': 'nxfc-metric-label' }, [ _('Wi-Fi 7 Temperature') ]),
					refs.wifiVal,
					E('div', { 'class': 'nxfc-metric-foot' }, [ _('MT7993 Radio') ])
				]),
				E('div', { 'class': 'nxfc-metric' }, [
					E('div', { 'class': 'nxfc-metric-label' }, [ _('2.5G PHY Temperature') ]),
					refs.phyVal,
					E('div', { 'class': 'nxfc-metric-foot' }, [ _('Ethernet PHY') ])
				]),
				E('div', { 'class': 'nxfc-metric' }, [
					E('div', { 'class': 'nxfc-metric-label' }, [ _('Fan Speed') ]),
					refs.pwmVal,
					E('div', { 'class': 'nxfc-bar' }, [ refs.pwmFill ]),
					refs.pwmFoot
				])
			]),
			E('div', { 'class': 'nxfc-card' }, [
				E('div', { 'class': 'nxfc-card-head' }, [
					E('div', { 'class': 'nxfc-seg' }, [ btnAuto, btnManual ]),
					E('label', { 'class': 'nxfc-toggle' }, [
						enableCheckbox,
						E('span', {}, [ _('Enable Fan Control') ])
					])
				]),
				autoPane,
				manualPane,
				E('div', { 'class': 'nxfc-foot' }, [
					E('span', { 'class': 'nxfc-note' }, [ _('Emergency overheat override forces 100% fan speed regardless of mode when temperature reaches safety threshold.') ]),
					saveBtn
				])
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
