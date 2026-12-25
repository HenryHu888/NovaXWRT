'use strict';
'require view';
'require form';
'require rpc';
'require ui';
'require uci';

const callStatus = rpc.declare({
	object: 'luci.v6dns_policy',
	method: 'status',
	expect: {}
});

const callFlush = rpc.declare({
	object: 'luci.v6dns_policy',
	method: 'flush',
	expect: {}
});

const callApply = rpc.declare({
	object: 'luci.v6dns_policy',
	method: 'apply',
	expect: {}
});

const callDigTest = rpc.declare({
	object: 'luci.v6dns_policy',
	method: 'dig_test',
	params: [ 'domain' ],
	expect: {}
});

function renderBadge(ok, textOk, textFail) {
	return E('span', {
		'class': 'label',
		'style': ok
			? 'display:inline-block;padding:2px 8px;border-radius:4px;font-weight:600;background:rgba(34,197,94,0.16);color:#16a34a;border:1px solid rgba(34,197,94,0.35);'
			: 'display:inline-block;padding:2px 8px;border-radius:4px;font-weight:600;background:rgba(239,68,68,0.16);color:#dc2626;border:1px solid rgba(239,68,68,0.35);'
	}, ok ? textOk : textFail);
}

function renderSetPreview(title, data) {
	const entries = (data && Array.isArray(data.entries)) ? data.entries : [];
	const count = (data && typeof data.count === 'number') ? data.count : 0;

	return E('div', {
		'class': 'cbi-section',
		'style': 'margin-top:12px;padding:12px;border:1px solid var(--border-color-medium, rgba(128,128,128,0.25));border-radius:8px;'
	}, [
		E('div', { 'style': 'display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;' }, [
			E('strong', {}, title),
			E('span', { 'style': 'opacity:0.8;font-size:0.9em;' }, _('%d entries').format(count))
		]),
		entries.length > 0
			? E('pre', {
				'style': 'max-height:160px;overflow:auto;margin:0;padding:8px;font-size:12px;background:rgba(128,128,128,0.08);border-radius:6px;'
			}, entries.join('\n'))
			: E('div', { 'style': 'opacity:0.7;font-size:0.9em;' }, _('Empty'))
	]);
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('v6dns_policy'),
			callStatus()
		]);
	},

	render: function(data) {
		const st = data[1] || {};
		const m = new form.Map('v6dns_policy', _('IPv6 & DNS Policy'),
			_('Zero-leak MosDNS v5 pipeline, forced A/AAAA overrides, custom DNS forwarding, and strict nftables IPv6 allowlist management.'));

		const s = m.section(form.NamedSection, 'global', 'global', _('Global Switches'));
		s.anonymous = false;
		s.addremove = false;

		let o;
		o = s.option(form.Flag, 'enabled', _('Enable IPv6 & DNS policy takeover'),
			_('Manage MosDNS v5 pipeline, dnsmasq forwarding, and nftables IPv6 allowlists automatically.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Flag, 'hijack_dns53', _('Enable LAN port 53 DNS hijack'),
			_('Redirect LAN TCP/UDP port 53 traffic to local dnsmasq via firewall4 to prevent DNS bypass.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Flag, 'block_dot853', _('Block LAN outbound DoT (port 853)'),
			_('Reject LAN TCP/UDP port 853 traffic toward WAN so clients cannot bypass local DNS policy via external DoT.'));
		o.default = '1';
		o.rmempty = false;

		return m.render().then(function(mapEl) {
			const statusBox = E('div', { 'class': 'cbi-section', 'style': 'margin-top:16px;' }, [
				E('h3', {}, _('Runtime Status')),
				E('div', {
					'style': 'display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:12px;margin-top:8px;'
				}, [
					E('div', { 'style': 'padding:12px;border:1px solid var(--border-color-medium, rgba(128,128,128,0.25));border-radius:8px;' }, [
						E('div', { 'style': 'opacity:0.75;font-size:0.85em;margin-bottom:6px;' }, _('MosDNS v5 Engine')),
						renderBadge(!!st.mosdns_running && !!st.mosdns_listening,
							_('Running (127.0.0.1:%s)').format(st.mosdns_port || '5335'),
							_('Stopped')),
						st.mosdns_pid ? E('div', { 'style': 'margin-top:6px;font-size:0.85em;opacity:0.75;' }, 'PID: ' + st.mosdns_pid) : ''
					]),
					E('div', { 'style': 'padding:12px;border:1px solid var(--border-color-medium, rgba(128,128,128,0.25));border-radius:8px;' }, [
						E('div', { 'style': 'opacity:0.75;font-size:0.85em;margin-bottom:6px;' }, _('PassWall SOCKS5 Tunnel')),
						renderBadge(!!st.passwall_socks_active,
							_('Connected (127.0.0.1:%s)').format(st.passwall_socks_port || '1070'),
							_('Offline (Overseas SERVFAIL)'))
					]),
					E('div', { 'style': 'padding:12px;border:1px solid var(--border-color-medium, rgba(128,128,128,0.25));border-radius:8px;' }, [
						E('div', { 'style': 'opacity:0.75;font-size:0.85em;margin-bottom:6px;' }, _('Firewall IPv6 Allowlists')),
						E('div', { 'style': 'font-size:0.95em;' },
							_('@ipv6_allow_static: %d | @ipv6_allow_dyn: %d').format(
								(st.static_set && st.static_set.count) || 0,
								(st.dyn_set && st.dyn_set.count) || 0
							)),
						st.last_apply ? E('div', { 'style': 'margin-top:6px;font-size:0.82em;opacity:0.7;' }, _('Last apply: %s').format(st.last_apply)) : ''
					])
				]),
				renderSetPreview(_('Static Allowlist (@ipv6_allow_static)'), st.static_set),
				renderSetPreview(_('Dynamic Allowlist (@ipv6_allow_dyn)'), st.dyn_set)
			]);

			const flushBtn = E('button', {
				'class': 'btn cbi-button cbi-button-reset',
				'click': ui.createHandlerFn(this, function() {
					return callFlush().then(function(res) {
						if (res && res.ok)
							ui.addNotification(null, E('p', {}, _('DNS cache and dynamic IPv6 allowlist flushed.')), 'info');
						else
							ui.addNotification(null, E('p', {}, _('Flush failed: %s').format((res && res.output) || 'unknown')), 'error');
						window.location.reload();
					});
				})
			}, _('Flush DNS Cache & Dynamic Allowlist'));

			const applyBtn = E('button', {
				'class': 'btn cbi-button cbi-button-apply',
				'style': 'margin-left:8px;',
				'click': ui.createHandlerFn(this, function() {
					return callApply().then(function(res) {
						if (res && res.ok)
							ui.addNotification(null, E('p', {}, _('Policy applied and services reloaded.')), 'info');
						else
							ui.addNotification(null, E('p', {}, _('Apply failed: %s').format((res && res.output) || 'unknown')), 'error');
						window.location.reload();
					});
				})
			}, _('Re-apply Policy Now'));

			const domainInput = E('input', {
				'type': 'text',
				'class': 'cbi-input-text',
				'placeholder': 'service.example.internal',
				'style': 'min-width:260px;margin-right:8px;'
			});

			const digOut = E('pre', {
				'style': 'display:none;margin-top:10px;padding:10px;font-size:12px;background:rgba(128,128,128,0.08);border-radius:6px;overflow:auto;'
			});

			const digBtn = E('button', {
				'class': 'btn cbi-button cbi-button-action',
				'click': ui.createHandlerFn(this, function() {
					const dom = (domainInput.value || '').trim();
					if (!dom) {
						ui.addNotification(null, E('p', {}, _('Please enter a domain name to test.')), 'warning');
						return;
					}
					digOut.style.display = 'block';
					digOut.textContent = _('Querying...');
					return callDigTest(dom).then(function(res) {
						if (!res || !res.ok) {
							digOut.textContent = _('Error: %s').format((res && res.error) || 'invalid domain');
							return;
						}
						const lines = [];
						lines.push('Domain: ' + res.domain);
						lines.push('');
						lines.push('[127.0.0.1#53 (dnsmasq)]');
						lines.push('  A   : ' + ((res.port53 && res.port53.A && res.port53.A.length) ? res.port53.A.join(', ') : '(empty / blocked)'));
						lines.push('  AAAA: ' + ((res.port53 && res.port53.AAAA && res.port53.AAAA.length) ? res.port53.AAAA.join(', ') : '(empty / blocked)'));
						lines.push('');
						lines.push('[127.0.0.1#' + (res.mosdns_port || '5335') + ' (MosDNS)]');
						lines.push('  A   : ' + ((res.port5335 && res.port5335.A && res.port5335.A.length) ? res.port5335.A.join(', ') : '(empty / blocked)'));
						lines.push('  AAAA: ' + ((res.port5335 && res.port5335.AAAA && res.port5335.AAAA.length) ? res.port5335.AAAA.join(', ') : '(empty / blocked)'));
						lines.push('');
						lines.push('[Firewall IPv6 Allowlist Check]');
						if (res.fw_hits && res.fw_hits.length) {
							res.fw_hits.forEach(function(h) {
								lines.push('  ' + h.ip6 + ' -> static: ' + (h.in_static ? 'HIT' : 'miss') + ', dyn: ' + (h.in_dyn ? 'HIT' : 'miss'));
							});
						} else {
							lines.push('  (no AAAA addresses returned)');
						}
						digOut.textContent = lines.join('\n');
					});
				})
			}, _('Run DNS Self-Test'));

			const toolsBox = E('div', { 'class': 'cbi-section', 'style': 'margin-top:16px;' }, [
				E('h3', {}, _('Diagnostics & Tools')),
				E('div', { 'style': 'margin-bottom:12px;' }, [ flushBtn, applyBtn ]),
				E('div', { 'style': 'display:flex;flex-wrap:wrap;align-items:center;gap:8px;' }, [ domainInput, digBtn ]),
				digOut
			]);

			return E('div', {}, [ mapEl, statusBox, toolsBox ]);
		});
	}
});
