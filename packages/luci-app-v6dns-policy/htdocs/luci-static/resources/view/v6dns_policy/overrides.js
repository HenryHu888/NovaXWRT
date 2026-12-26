'use strict';
'require view';
'require form';
'require novax as nx';
'require validation';

return view.extend({
	render: function() {
		const m = new form.Map('v6dns_policy', _('Forced DNS Records'));

		const s = m.section(form.GridSection, 'override', _('Forced A / AAAA Override Rules'));
		s.addremove = true;
		s.anonymous = true;
		s.sortable = true;

		let o;
		o = s.option(form.Flag, 'enabled', _('Enable'));
		o.default = '1';
		o.editable = true;
		o.rmempty = false;

		o = s.option(form.ListValue, 'match_type', _('Match Type'));
		o.modalonly = true;
		o.value('full', _('Exact domain (full)'));
		o.value('domain', _('Domain suffix (domain)'));
		o.default = 'full';
		o.rmempty = false;

		o = s.option(form.Value, 'domain', _('Domain'));
		o.placeholder = 'service.example.internal';
		o.datatype = 'hostname';
		o.rmempty = false;

		o = s.option(form.ListValue, 'record_type', _('Record Type'));
		o.value('AAAA', 'AAAA (IPv6)');
		o.value('A', 'A (IPv4)');
		o.default = 'AAAA';
		o.rmempty = false;

		o = s.option(form.Value, 'target_ip', _('Target IP Address'));
		o.placeholder = '2001:db8::1';
		o.rmempty = false;
		o.validate = function(section_id, value) {
			const v = (value || '').trim();
			const rtypeEl = this.section.getUIElement(section_id, 'record_type');
			const rtype = rtypeEl ? rtypeEl.getValue() : 'AAAA';
			if (rtype === 'AAAA') {
				if (!validation.parseIPv6(v))
					return _('Must be a valid IPv6 address (e.g. 2001:db8::1)');
			} else {
				if (!validation.parseIPv4(v))
					return _('Must be a valid IPv4 address (e.g. 192.0.2.10)');
			}
			return true;
		};

		o = s.option(form.Flag, 'block_other_family', _('Block Other Family'));
		o.modalonly = true;
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Flag, 'allow_fw_ipv6', _('Sync to Firewall IPv6 Allowlist'));
		o.modalonly = true;
		o.default = '1';
		o.depends('record_type', 'AAAA');
		o.rmempty = false;

		o = s.option(form.Value, 'remark', _('Remark'));
		o.placeholder = _('Optional note');
		o.optional = true;
		o.modalonly = true;

		return m.render().then(node => nx.page('rules', [node]));
	}
});
