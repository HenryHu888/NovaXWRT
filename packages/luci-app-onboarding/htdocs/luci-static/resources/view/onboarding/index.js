'use strict';
'require view';
'require rpc';

const callGetState = rpc.declare({
	object: 'luci.onboarding',
	method: 'get_state',
	expect: {}
});

const callSkip = rpc.declare({
	object: 'luci.onboarding',
	method: 'skip',
	expect: {}
});

const callScanWifi = rpc.declare({
	object: 'luci.onboarding',
	method: 'scan_wifi',
	nobatch: true,
	expect: { results: [] }
});

const callSubscribePasswall = rpc.declare({
	object: 'luci.onboarding',
	method: 'subscribe_passwall',
	params: [ 'remark', 'url' ],
	nobatch: true,
	expect: {}
});

const callApply = rpc.declare({
	object: 'luci.onboarding',
	method: 'apply',
	params: [
		'wan_mode', 'pppoe_user', 'pppoe_pass',
		'static_ip', 'static_netmask', 'static_gateway',
		'wisp_radio', 'wisp_ssid', 'wisp_key', 'wisp_encryption',
		'bypass_ip', 'bypass_gateway',
		'wifi_ssid', 'wifi_password', 'wifi_iot_enabled', 'wifi_iot_ssid',
		'passwall_remark', 'passwall_url',
		'admin_password'
	],
	expect: {}
});

const STYLE_CSS = `
.nxob-wrap { max-width: 840px; margin: 0 auto; padding: .25rem 0 2rem; display: flex; flex-direction: column; gap: 1rem; }
.nxob-hero { display: flex; align-items: flex-start; justify-content: space-between; flex-wrap: wrap; gap: .85rem; }
.nxob-brand { display: flex; flex-direction: column; gap: .3rem; }
.nxob-title { margin: 0; font-size: 1.55rem; font-weight: 700; letter-spacing: -.01em; color: var(--text, inherit); }
.nxob-sub { margin: 0; font-size: .86rem; color: var(--text-2, #6b7280); }
.nxob-skip { border: 1px solid var(--line-2, #c1c7ce); background: var(--s2, #fff); color: var(--text-2, #4b5563); padding: .5rem .95rem; border-radius: var(--r, 8px); font-size: .82rem; font-weight: 600; cursor: pointer; transition: all .15s ease; }
.nxob-skip:hover { color: var(--text, #111); border-color: var(--accent-line, #8db20f); }
.nxob-badges { display: flex; flex-wrap: wrap; gap: .45rem; }
.nxob-chip { display: inline-flex; align-items: center; gap: .35rem; padding: .28rem .68rem; border-radius: 999px; font-size: .75rem; font-weight: 600; background: var(--accent-soft, rgba(122,163,0,.13)); color: var(--accent-text, #4b6600); }
.nxob-card { background: var(--s2, #fff); border: 1px solid var(--line, #d6dade); border-radius: var(--r-lg, 10px); padding: 1.15rem 1.25rem; display: flex; flex-direction: column; gap: .95rem; }
.nxob-card-head { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: .6rem; }
.nxob-card-title { margin: 0; font-size: 1.02rem; font-weight: 700; color: var(--text, inherit); display: flex; align-items: center; gap: .5rem; }
.nxob-step-num { display: inline-flex; align-items: center; justify-content: center; width: 1.45rem; height: 1.45rem; border-radius: 999px; font-size: .76rem; font-weight: 700; font-family: var(--mono, monospace); background: var(--accent, #c8f031); color: var(--accent-ink, #151b00); }
.nxob-link-pill { display: inline-flex; align-items: center; gap: .4rem; padding: .26rem .7rem; border-radius: 999px; font-size: .76rem; font-weight: 600; font-family: var(--mono, monospace); }
.nxob-link-pill.up { background: var(--ok-soft, rgba(11,127,108,.12)); color: var(--ok-text, #0a7262); }
.nxob-link-pill.down { background: var(--warn-soft, rgba(214,138,0,.15)); color: var(--warn-text, #875000); }
.nxob-dot { width: 7px; height: 7px; border-radius: 50%; background: currentColor; display: inline-block; }
.nxob-seg { display: flex; flex-wrap: wrap; background: var(--seg-bg, var(--s3, #eef0f3)); padding: 4px; border-radius: var(--r, 8px); gap: 4px; }
.nxob-seg-btn { flex: 1 1 115px; border: none; background: transparent; color: var(--text-2, #4b5563); padding: .52rem .75rem; border-radius: calc(var(--r, 8px) - 2px); font-size: .84rem; font-weight: 600; cursor: pointer; transition: all .15s ease; text-align: center; }
.nxob-seg-btn.active { background: var(--seg-on, var(--s2, #fff)); color: var(--text, #111); box-shadow: var(--seg-on-ring, inset 0 0 0 1px #8db20f); }
.nxob-hint { margin: 0; padding: .65rem .85rem; border-radius: var(--r, 8px); background: var(--s3, #f3f4f6); font-size: .82rem; color: var(--text-2, #4b5563); line-height: 1.5; }
.nxob-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: .85rem; }
.nxob-field { display: flex; flex-direction: column; gap: .32rem; }
.nxob-field label { font-size: .8rem; font-weight: 600; color: var(--text-2, #4b5563); }
.nxob-field input[type="text"], .nxob-field input[type="password"], .nxob-field input[type="url"] { width: 100%; box-sizing: border-box; height: var(--ctl-h, 2.35rem); }
.nxob-pwd-wrap { position: relative; display: flex; align-items: center; }
.nxob-pwd-wrap input { width: 100%; padding-right: 3.4rem !important; box-sizing: border-box; }
.nxob-eye { position: absolute; right: .4rem; border: none; background: transparent; color: var(--text-2, #6b7280); font-size: .76rem; font-weight: 600; cursor: pointer; padding: .25rem .45rem; border-radius: var(--r-sm, 4px); }
.nxob-eye:hover { background: var(--s3, #eef0f3); color: var(--text, #111); }
.nxob-check-row { display: inline-flex; align-items: center; gap: .5rem; font-size: .85rem; font-weight: 500; cursor: pointer; color: var(--text, inherit); user-select: none; }
.nxob-scan-bar { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: .6rem; }
.nxob-scan-list { max-height: 220px; overflow-y: auto; border: 1px solid var(--line, #d6dade); border-radius: var(--r, 8px); display: flex; flex-direction: column; }
.nxob-scan-item { display: flex; align-items: center; justify-content: space-between; gap: .75rem; padding: .55rem .85rem; border-bottom: 1px solid var(--line, #e5e7eb); cursor: pointer; background: transparent; text-align: left; border-left: none; border-right: none; border-top: none; width: 100%; color: var(--text, inherit); font-size: .84rem; }
.nxob-scan-item:last-child { border-bottom: none; }
.nxob-scan-item:hover { background: var(--s3, #f3f4f6); }
.nxob-scan-item.selected { background: var(--accent-soft, rgba(122,163,0,.15)); }
.nxob-scan-meta { font-size: .75rem; font-family: var(--mono, monospace); color: var(--text-2, #6b7280); display: flex; gap: .5rem; align-items: center; }
.nxob-sub-status { font-size: .82rem; font-weight: 600; padding: .5rem .75rem; border-radius: var(--r, 8px); display: none; }
.nxob-sub-status.ok { display: block; background: var(--ok-soft, rgba(11,127,108,.12)); color: var(--ok-text, #0a7262); }
.nxob-sub-status.err { display: block; background: var(--err-soft, rgba(196,43,43,.1)); color: var(--err-text, #b02525); }
.nxob-cta-bar { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: .85rem; padding-top: .25rem; }
.nxob-cta-btn { border: none; background: var(--accent, #c8f031); color: var(--accent-ink, #151b00); padding: .72rem 1.6rem; border-radius: var(--r, 8px); font-size: .95rem; font-weight: 700; cursor: pointer; transition: background .15s ease; }
.nxob-cta-btn:hover { background: var(--accent-hover, #b9e421); }
.nxob-cta-btn:disabled { opacity: .6; cursor: not-allowed; }
.nxob-err { padding: .65rem .9rem; border-radius: var(--r, 8px); background: var(--err-soft, rgba(196,43,43,.1)); color: var(--err-text, #b02525); font-size: .84rem; font-weight: 600; }
.nxob-done { text-align: center; padding: 2rem 1.5rem; background: var(--s2, #fff); border: 1px solid var(--line, #d6dade); border-radius: var(--r-xl, 12px); display: flex; flex-direction: column; align-items: center; gap: .85rem; }
.nxob-done-count { font-size: 2rem; font-weight: 700; font-family: var(--mono, monospace); color: var(--accent-text, #4b6600); }
@media (max-width: 600px) {
	.nxob-wrap { padding: 0 0 1.5rem; }
	.nxob-card { padding: 1rem; }
	.nxob-cta-btn { width: 100%; }
}
`;

function createPasswordInput(placeholder, initialValue) {
	const inp = E('input', {
		'type': 'password',
		'autocomplete': 'new-password',
		'placeholder': placeholder || '',
		'value': initialValue || ''
	});
	const toggleBtn = E('button', {
		'type': 'button',
		'class': 'nxob-eye',
		'click': function() {
			const hidden = (inp.type === 'password');
			inp.type = hidden ? 'text' : 'password';
			toggleBtn.textContent = hidden ? _('Hide') : _('Show');
		}
	}, [ _('Show') ]);

	return {
		input: inp,
		wrap: E('div', { 'class': 'nxob-pwd-wrap' }, [ inp, toggleBtn ])
	};
}

return view.extend({
	load: function() {
		return callGetState();
	},

	render: function(state) {
		const st = state || {};
		const platform = st.platform || {};
		const wan = st.wan || {};
		const wifi = st.wifi || {};
		const pw = st.passwall || {};
		const link = wan.link || {};
		const hasWifi = !!platform.has_wifi;
		const isMT3600 = !!platform.is_mt3600be;
		const hasPasswall = !!pw.installed;

		let selectedMode = wan.mode || 'dhcp';
		if (hasWifi && selectedMode === 'bypass') selectedMode = 'dhcp';
		if (!hasWifi && selectedMode === 'wisp') selectedMode = 'dhcp';

		let subAlreadyFetched = false;

		const container = E('div', { 'class': 'nxob-wrap' });
		const errorBanner = E('div', { 'class': 'nxob-err', 'style': 'display:none;' });
		const showError = function(msg) {
			if (!msg) {
				errorBanner.style.display = 'none';
				errorBanner.textContent = '';
			} else {
				errorBanner.textContent = msg;
				errorBanner.style.display = 'block';
				errorBanner.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
			}
		};

		const skipBtn = E('button', {
			'type': 'button',
			'class': 'nxob-skip',
			'click': function() {
				skipBtn.disabled = true;
				try {
					if (window.sessionStorage)
						window.sessionStorage.setItem('novax_onboarding_skipped', '1');
				} catch (e) {}
				callSkip().catch(function() {}).finally(function() {
					window.location.href = L.url('admin/dashboard');
				});
			}
		}, [ _('Skip Wizard (Use Default Config)') ]);

		const featureBadges = isMT3600
			? [
				_('CPU 2.0GHz -O2'),
				_('Wi-Fi 7 MLO (EHT160+40 · AU Max TX)'),
				_('HNAT Fast-Bind & NAT66'),
				_('BBR + FQ & UDP FullCone'),
				_('MosDNS Zero-Leak'),
				_('PassWall Auto-URLTest')
			]
			: [
				_('x86_64 -O2 EFI + QCOW2'),
				_('BBR + FQ & Flow Offload'),
				_('NAT66 & UDP FullCone'),
				_('MosDNS Zero-Leak'),
				_('PassWall Auto-URLTest')
			];

		let linkText = _('WAN Unplugged');
		if (link.carrier) {
			linkText = (link.speed && link.speed > 0)
				? '%s · %dM'.format(_('WAN Connected'), link.speed)
				: _('WAN Connected');
		}
		if (link.up && link.ipv4)
			linkText += ' (%s)'.format(link.ipv4);

		const linkPill = E('span', {
			'class': 'nxob-link-pill ' + (link.carrier ? 'up' : 'down')
		}, [
			E('span', { 'class': 'nxob-dot' }),
			E('span', {}, [ linkText ])
		]);

		let stepNum = 1;

		// Card 1: Internet Connection
		const modes = [
			{ id: 'dhcp', label: _('Dynamic IP (DHCP)') },
			{ id: 'pppoe', label: _('Broadband (PPPoE)') },
			{ id: 'static', label: _('Static IP') }
		];
		if (hasWifi)
			modes.push({ id: 'wisp', label: _('Wireless Repeater (WISP)') });
		else
			modes.push({ id: 'bypass', label: _('Side Router Mode') });

		const modeButtons = {};
		const segBar = E('div', { 'class': 'nxob-seg' }, modes.map(function(m) {
			const b = E('button', {
				'type': 'button',
				'class': 'nxob-seg-btn' + (selectedMode === m.id ? ' active' : ''),
				'click': function() {
					selectedMode = m.id;
					syncWanMode();
				}
			}, [ m.label ]);
			modeButtons[m.id] = b;
			return b;
		}));

		const paneDhcp = E('p', { 'class': 'nxob-hint' }, [
			_('No configuration needed when connected behind an ISP modem/router with DHCP. Just plug in the WAN cable and go.')
		]);

		const pppoeUserInp = E('input', {
			'type': 'text',
			'placeholder': _('ISP broadband account'),
			'value': wan.pppoe_user || ''
		});
		const pppoePassField = createPasswordInput(_('ISP broadband password'), '');
		const panePppoe = E('div', { 'class': 'nxob-grid' }, [
			E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Broadband Account') ]), pppoeUserInp ]),
			E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Broadband Password') ]), pppoePassField.wrap ])
		]);

		const staticIpInp = E('input', { 'type': 'text', 'placeholder': '192.168.1.2', 'value': wan.static_ip || '' });
		const staticMaskInp = E('input', { 'type': 'text', 'placeholder': '255.255.255.0', 'value': wan.static_netmask || '255.255.255.0' });
		const staticGwInp = E('input', { 'type': 'text', 'placeholder': '192.168.1.1', 'value': wan.static_gateway || '' });
		const paneStatic = E('div', { 'class': 'nxob-grid' }, [
			E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('IPv4 Address') ]), staticIpInp ]),
			E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Subnet Mask') ]), staticMaskInp ]),
			E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Default Gateway') ]), staticGwInp ])
		]);

		let wispSelectedRadio = wifi.wisp_radio || '';
		let wispSelectedEnc = 'psk2';
		const wispSsidInp = E('input', {
			'type': 'text',
			'placeholder': _('Select from scan results or type SSID'),
			'value': wifi.wisp_ssid || ''
		});
		const wispKeyField = createPasswordInput(_('Leave blank if upstream Wi-Fi is open'), '');
		const scanListBox = E('div', { 'class': 'nxob-scan-list', 'style': 'display:none;' });
		const scanStatus = E('span', { 'style': 'font-size:.8rem;color:var(--text-2,#6b7280);' });

		const scanBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button',
			'click': function() {
				scanBtn.disabled = true;
				scanStatus.textContent = _('Scanning nearby Wi-Fi networks...');
				scanListBox.style.display = 'none';
				scanListBox.innerHTML = '';

				callScanWifi().then(function(res) {
					const items = Array.isArray(res) ? res : (res && Array.isArray(res.results) ? res.results : []);
					if (!items.length) {
						scanStatus.textContent = _('No nearby networks found. You can enter the SSID manually.');
						return;
					}
					scanStatus.textContent = _('Found %d networks. Click one to select:').format(items.length);
					scanListBox.style.display = 'flex';
					items.forEach(function(ap) {
						const row = E('button', {
							'type': 'button',
							'class': 'nxob-scan-item',
							'click': function() {
								wispSsidInp.value = ap.ssid;
								wispSelectedRadio = ap.radio || '';
								wispSelectedEnc = ap.encryption || 'psk2';
								Array.prototype.forEach.call(scanListBox.children, function(c) {
									c.classList.remove('selected');
								});
								row.classList.add('selected');
							}
						}, [
							E('strong', {}, [ ap.ssid ]),
							E('span', { 'class': 'nxob-scan-meta' }, [
								E('span', {}, [ (ap.band || '').toUpperCase() ]),
								E('span', {}, [ '%d dBm'.format(ap.signal || 0) ]),
								E('span', {}, [ ap.secured ? _('Encrypted') : _('Open') ])
							])
						]);
						scanListBox.appendChild(row);
					});
				}).catch(function() {
					scanStatus.textContent = _('Scan failed. Please enter the upstream SSID manually.');
				}).finally(function() {
					scanBtn.disabled = false;
				});
			}
		}, [ _('Scan Nearby Wi-Fi') ]);

		const paneWisp = E('div', { 'style': 'display:flex;flex-direction:column;gap:.75rem;' }, [
			E('div', { 'class': 'nxob-scan-bar' }, [ scanBtn, scanStatus ]),
			scanListBox,
			E('div', { 'class': 'nxob-grid' }, [
				E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Upstream Wi-Fi Name (SSID)') ]), wispSsidInp ]),
				E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Upstream Wi-Fi Password') ]), wispKeyField.wrap ])
			])
		]);

		const bypassIpInp = E('input', {
			'type': 'text',
			'placeholder': '192.168.1.2',
			'value': wan.lan_gateway ? (wan.lan_ip || '') : ''
		});
		const bypassGwInp = E('input', {
			'type': 'text',
			'placeholder': '192.168.1.1',
			'value': wan.lan_gateway || ''
		});
		const paneBypass = E('div', { 'style': 'display:flex;flex-direction:column;gap:.75rem;' }, [
			E('p', { 'class': 'nxob-hint' }, [
				_('Assign an unused IP in your main router subnet. LAN DHCP/RA on NovaXWRT will be disabled automatically to avoid conflicts.')
			]),
			E('div', { 'class': 'nxob-grid' }, [
				E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('NovaXWRT LAN IP') ]), bypassIpInp ]),
				E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Main Router Gateway IP') ]), bypassGwInp ])
			])
		]);

		const syncWanMode = function() {
			Object.keys(modeButtons).forEach(function(id) {
				modeButtons[id].classList.toggle('active', id === selectedMode);
			});
			paneDhcp.style.display = (selectedMode === 'dhcp') ? 'block' : 'none';
			panePppoe.style.display = (selectedMode === 'pppoe') ? 'grid' : 'none';
			paneStatic.style.display = (selectedMode === 'static') ? 'grid' : 'none';
			paneWisp.style.display = (selectedMode === 'wisp') ? 'flex' : 'none';
			paneBypass.style.display = (selectedMode === 'bypass') ? 'flex' : 'none';
		};
		syncWanMode();

		const cardWan = E('div', { 'class': 'nxob-card' }, [
			E('div', { 'class': 'nxob-card-head' }, [
				E('h3', { 'class': 'nxob-card-title' }, [
					E('span', { 'class': 'nxob-step-num' }, [ String(stepNum++) ]),
					E('span', {}, [ _('Internet Connection') ])
				]),
				linkPill
			]),
			segBar,
			paneDhcp,
			panePppoe,
			paneStatic,
			hasWifi ? paneWisp : paneBypass
		]);

		// Card 2: Full-Speed Wi-Fi 7 MLO (MT3600BE / Wi-Fi devices only)
		const wifiSsidInp = E('input', {
			'type': 'text',
			'placeholder': 'NovaXWRT',
			'value': wifi.ssid || 'NovaXWRT'
		});
		const wifiPwdField = createPasswordInput(
			wifi.is_default_key
				? _('Default factory password is 12345678 — enter ≥8 chars to set your own WPA3-SAE password')
				: _('Leave blank to keep current WPA3-SAE password, or enter ≥8 chars to change'),
			''
		);
		const wifiIotCb = E('input', {
			'type': 'checkbox',
			'checked': wifi.iot_enabled ? 'checked' : null
		});
		const wifiIotSsidInp = E('input', {
			'type': 'text',
			'placeholder': 'NovaXWRT-IoT',
			'value': wifi.iot_ssid || 'NovaXWRT-IoT'
		});
		const wifiIotBox = E('div', { 'class': 'nxob-field' }, [
			E('label', {}, [ _('Legacy / IoT Wi-Fi Name (2.4GHz WPA2/WPA3 Mixed)') ]),
			wifiIotSsidInp
		]);
		const syncIotBox = function() {
			wifiIotBox.style.display = wifiIotCb.checked ? 'flex' : 'none';
		};
		wifiIotCb.addEventListener('change', syncIotBox);
		syncIotBox();

		const cardWifi = hasWifi ? E('div', { 'class': 'nxob-card' }, [
			E('div', { 'class': 'nxob-card-head' }, [
				E('h3', { 'class': 'nxob-card-title' }, [
					E('span', { 'class': 'nxob-step-num' }, [ String(stepNum++) ]),
					E('span', {}, [ _('Wi-Fi 7 MLO Wireless') ])
				]),
				E('span', { 'class': 'nxob-link-pill up' }, [
					E('span', { 'class': 'nxob-dot' }),
					E('span', {}, [ _('Wi-Fi 7 MLO Active (2.4G EHT40 + 5G EHT160 · AU Max TX)') ])
				])
			]),
			E('div', { 'class': 'nxob-grid' }, [
				E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Wi-Fi 7 MLO Name (SSID)') ]), wifiSsidInp ]),
				E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Wi-Fi 7 Password (WPA3-SAE)') ]), wifiPwdField.wrap ])
			]),
			E('label', { 'class': 'nxob-check-row' }, [
				wifiIotCb,
				E('span', {}, [ _('Enable extra Legacy / IoT Wi-Fi (WPA2/WPA3 Mixed, non-MLO)') ])
			]),
			wifiIotBox
		]) : null;

		// Card 3: PassWall One-Click Subscription (both platforms)
		const pwRemarkInp = E('input', {
			'type': 'text',
			'placeholder': _('Primary Subscription'),
			'value': pw.sub_remark || _('Primary Subscription')
		});
		const pwUrlInp = E('input', {
			'type': 'url',
			'placeholder': _('https://... Paste Clash / Sing-Box / V2Ray subscription URL (optional)'),
			'value': pw.sub_url || ''
		});
		const pwStatusEl = E('div', { 'class': 'nxob-sub-status' });
		if (pw.node_count > 0) {
			pwStatusEl.className = 'nxob-sub-status ok';
			pwStatusEl.textContent = _('Imported %d nodes · Auto-URLTest smart routing ready').format(pw.node_count);
		}

		const pwFetchBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-apply',
			'click': function() {
				const u = pwUrlInp.value.trim();
				if (!u || !/^https?:\/\//.test(u)) {
					pwStatusEl.className = 'nxob-sub-status err';
					pwStatusEl.textContent = _('Please paste a valid HTTP/HTTPS subscription URL first.');
					return;
				}
				pwFetchBtn.disabled = true;
				pwFetchBtn.textContent = _('Fetching & Activating...');
				pwStatusEl.className = 'nxob-sub-status';
				pwStatusEl.style.display = 'none';

				callSubscribePasswall(pwRemarkInp.value.trim() || _('Primary Subscription'), u).then(function(res) {
					if (res && res.ok) {
						subAlreadyFetched = true;
						pwStatusEl.className = 'nxob-sub-status ok';
						pwStatusEl.textContent = _('Imported %d nodes · Auto-URLTest smart routing ready').format(res.count || 0);
					} else {
						pwStatusEl.className = 'nxob-sub-status err';
						pwStatusEl.textContent = (res && res.error) ? res.error : _('Subscription fetch failed.');
					}
				}).catch(function(err) {
					pwStatusEl.className = 'nxob-sub-status err';
					pwStatusEl.textContent = _('Subscription fetch failed: ') + (err && err.message ? err.message : String(err));
				}).finally(function() {
					pwFetchBtn.disabled = false;
					pwFetchBtn.textContent = _('Fetch Subscription & Enable Smart Routing');
				});
			}
		}, [ _('Fetch Subscription & Enable Smart Routing') ]);

		const cardPasswall = hasPasswall ? E('div', { 'class': 'nxob-card' }, [
			E('div', { 'class': 'nxob-card-head' }, [
				E('h3', { 'class': 'nxob-card-title' }, [
					E('span', { 'class': 'nxob-step-num' }, [ String(stepNum++) ]),
					E('span', {}, [ _('PassWall Subscription (Optional)') ])
				]),
				E('span', { 'class': 'nxob-chip' }, [ _('Sing-Box URLTest · Mainland Bypass · Auto-Start') ])
			]),
			E('p', { 'class': 'nxob-hint' }, [
				_('Paste a single subscription URL: NovaXWRT automatically filters junk nodes, binds all valid nodes to lowest-latency URLTest, enables China bypass + hardware offload, and activates MosDNS overseas DoH.')
			]),
			E('div', { 'class': 'nxob-grid' }, [
				E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Subscription Name') ]), pwRemarkInp ]),
				E('div', { 'class': 'nxob-field' }, [ E('label', {}, [ _('Subscription URL') ]), pwUrlInp ])
			]),
			E('div', { 'class': 'nxob-scan-bar' }, [ pwFetchBtn ]),
			pwStatusEl
		]) : null;

		// Card 4: Admin Password
		const sameAsWifiCb = E('input', {
			'type': 'checkbox',
			'checked': hasWifi ? 'checked' : null
		});
		const adminPwdField = createPasswordInput(_('Leave blank to keep current router password'), '');
		const adminPwdBox = E('div', { 'class': 'nxob-field' }, [
			E('label', {}, [ _('Router Admin Password (root)') ]),
			adminPwdField.wrap
		]);
		const adminSameNote = E('p', { 'class': 'nxob-hint' }, [
			_('Admin password will automatically match the Wi-Fi password entered above (if left blank, router password stays unchanged).')
		]);

		const syncAdminPwd = function() {
			if (!hasWifi) {
				adminPwdBox.style.display = 'flex';
				adminSameNote.style.display = 'none';
				return;
			}
			const useSame = sameAsWifiCb.checked;
			adminPwdBox.style.display = useSame ? 'none' : 'flex';
			adminSameNote.style.display = useSame ? 'block' : 'none';
		};
		sameAsWifiCb.addEventListener('change', syncAdminPwd);
		syncAdminPwd();

		const cardAdmin = E('div', { 'class': 'nxob-card' }, [
			E('div', { 'class': 'nxob-card-head' }, [
				E('h3', { 'class': 'nxob-card-title' }, [
					E('span', { 'class': 'nxob-step-num' }, [ String(stepNum++) ]),
					E('span', {}, [ _('Admin Password') ])
				]),
				hasWifi ? E('label', { 'class': 'nxob-check-row' }, [
					sameAsWifiCb,
					E('span', {}, [ _('Use same password as Wi-Fi') ])
				]) : ''
			]),
			adminSameNote,
			adminPwdBox
		]);

		// Main CTA
		const submitBtn = E('button', {
			'type': 'button',
			'class': 'nxob-cta-btn',
			'click': function() {
				showError('');
				const wifiPwd = hasWifi ? wifiPwdField.input.value : '';
				const adminPwd = (hasWifi && sameAsWifiCb.checked) ? wifiPwd : adminPwdField.input.value;
				const subUrl = (hasPasswall && !subAlreadyFetched) ? pwUrlInp.value.trim() : '';

				if (selectedMode === 'pppoe' && (!pppoeUserInp.value.trim() || !pppoePassField.input.value)) {
					showError(_('Please enter both your broadband account and password.'));
					return;
				}
				if (selectedMode === 'static' && (!staticIpInp.value.trim() || !staticGwInp.value.trim())) {
					showError(_('Please enter a valid static IPv4 address and gateway.'));
					return;
				}
				if (selectedMode === 'wisp' && !wispSsidInp.value.trim()) {
					showError(_('Please select or enter an upstream Wi-Fi network name.'));
					return;
				}
				if (selectedMode === 'bypass' && (!bypassIpInp.value.trim() || !bypassGwInp.value.trim())) {
					showError(_('Please enter both the side-router IP and main router gateway IP.'));
					return;
				}
				if (hasWifi && wifiPwd.length > 0 && wifiPwd.length < 8) {
					showError(_('Wi-Fi password must be at least 8 characters.'));
					return;
				}
				if (subUrl && !/^https?:\/\//.test(subUrl)) {
					showError(_('Please enter a valid HTTP/HTTPS PassWall subscription URL.'));
					return;
				}

				submitBtn.disabled = true;
				submitBtn.textContent = _('Saving & Applying...');

				callApply(
					selectedMode,
					pppoeUserInp.value.trim(),
					pppoePassField.input.value,
					staticIpInp.value.trim(),
					staticMaskInp.value.trim() || '255.255.255.0',
					staticGwInp.value.trim(),
					wispSelectedRadio,
					wispSsidInp.value.trim(),
					wispKeyField.input.value,
					wispSelectedEnc,
					bypassIpInp.value.trim(),
					bypassGwInp.value.trim(),
					hasWifi ? wifiSsidInp.value.trim() : '',
					wifiPwd,
					hasWifi ? wifiIotCb.checked : false,
					hasWifi ? wifiIotSsidInp.value.trim() : '',
					hasPasswall ? (pwRemarkInp.value.trim() || _('Primary Subscription')) : '',
					subUrl,
					adminPwd
				).then(function(res) {
					if (!res || !res.ok) {
						showError((res && res.error) ? res.error : _('Failed to save settings.'));
						submitBtn.disabled = false;
						submitBtn.textContent = _('Save & Launch NovaXWRT');
						return;
					}

					const targetIp = res.redirect_ip || wan.lan_ip || '10.0.0.1';
					const proto = window.location.protocol || 'http:';
					const targetUrl = '%s//%s/cgi-bin/luci/admin/dashboard'.format(proto, targetIp);
					let seconds = res.wifi_changed ? 10 : 5;

					const countEl = E('div', { 'class': 'nxob-done-count' }, [ '%ds'.format(seconds) ]);
					const hintEl = E('p', { 'class': 'nxob-sub', 'style': 'max-width:480px;line-height:1.6;' }, [
						res.wifi_changed
							? _('Configuration saved! Wi-Fi 7 MLO is restarting — please reconnect to your new Wi-Fi network, then open %s.').format(targetUrl)
							: _('Configuration saved! Network services are reloading and will automatically open the NovaXWRT dashboard.')
					]);

					container.innerHTML = '';
					container.appendChild(E('style', {}, [ STYLE_CSS ]));
					container.appendChild(E('div', { 'class': 'nxob-done' }, [
						E('h2', { 'class': 'nxob-title' }, [ _('NovaXWRT is Ready') ]),
						countEl,
						hintEl,
						E('a', { 'class': 'nxob-cta-btn', 'href': targetUrl, 'style': 'text-decoration:none;' }, [
							_('Open Dashboard Now')
						])
					]));

					const timer = window.setInterval(function() {
						seconds -= 1;
						if (seconds <= 0) {
							window.clearInterval(timer);
							window.location.href = targetUrl;
						} else {
							countEl.textContent = '%ds'.format(seconds);
						}
					}, 1000);
				}).catch(function(err) {
					showError(_('Request failed: ') + (err && err.message ? err.message : String(err)));
					submitBtn.disabled = false;
					submitBtn.textContent = _('Save & Launch NovaXWRT');
				});
			}
		}, [ _('Save & Launch NovaXWRT') ]);

		container.appendChild(E('style', {}, [ STYLE_CSS ]));
		container.appendChild(E('div', { 'class': 'nxob-hero' }, [
			E('div', { 'class': 'nxob-brand' }, [
				E('h2', { 'class': 'nxob-title' }, [ _('Welcome to NovaXWRT') ]),
				E('p', { 'class': 'nxob-sub' }, [
					_('Full-speed performance, Wi-Fi 7 MLO, BBR+FQ, NAT66, UDP FullCone, MosDNS, and PassWall auto-routing are pre-tuned out of the box.')
				])
			]),
			skipBtn
		]));
		container.appendChild(E('div', { 'class': 'nxob-badges' }, featureBadges.map(function(txt) {
			return E('span', { 'class': 'nxob-chip' }, [ txt ]);
		})));
		container.appendChild(errorBanner);
		container.appendChild(cardWan);
		if (cardWifi)
			container.appendChild(cardWifi);
		if (cardPasswall)
			container.appendChild(cardPasswall);
		container.appendChild(cardAdmin);
		container.appendChild(E('div', { 'class': 'nxob-cta-bar' }, [
			E('span', { 'class': 'nxob-sub' }, [ _('You can reopen this wizard anytime under System → Quick Setup Wizard.') ]),
			submitBtn
		]));

		return container;
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
