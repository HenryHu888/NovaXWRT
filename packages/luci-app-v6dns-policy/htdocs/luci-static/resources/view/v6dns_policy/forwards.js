'use strict';
'require view';
'require form';
'require novax as nx';

return view.extend({
	render: function() {
		const m = new form.Map('v6dns_policy', _('Custom DNS Forwards'));

		const s = m.section(form.GridSection, 'forward', _('Custom Forwarding Rules'));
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
		o.value('domain', _('Domain suffix (domain)'));
		o.value('full', _('Exact domain (full)'));
		o.value('keyword', _('Keyword (keyword)'));
		o.default = 'domain';
		o.rmempty = false;

		o = s.option(form.Value, 'domain', _('Domain Rule'));
		o.placeholder = 'service.example.internal';
		o.rmempty = false;
		o.validate = function(section_id, value) {
			const v = (value || '').trim();
			if (!/^[A-Za-z0-9._-]+$/.test(v))
				return _('Only letters, digits, dots, underscores, and hyphens are allowed');
			return true;
		};

		o = s.option(form.ListValue, 'target_type', _('Forward Target'));
		o.value('custom', _('Custom Upstream DNS'));
		o.value('domestic_doh', _('Force Direct Domestic DoH'));
		o.value('passwall_proxy', _('Force PassWall Proxy DNS'));
		o.default = 'custom';
		o.rmempty = false;

		o = s.option(form.Value, 'upstream', _('Custom Upstream Address'));
		o.placeholder = '192.0.2.53:53';
		o.depends('target_type', 'custom');
		o.rmempty = false;
		o.validate = function(sid, v) {
			if (!/^(?:(?:udp|tcp|tls|quic|https):\/\/)?(?:[a-z0-9.-]+|\[[0-9a-f:]+\])(?::\d{1,5})?(?:\/[^\s"'\\]*)?$/i.test(v))
				return _('Invalid DNS upstream');
			const port = v.match(/:(\d+)(?:\/|$)/);
			return !port || (+port[1] > 0 && +port[1] < 65536) || _('Invalid port');
		};

		o = s.option(form.Flag, 'allow_aaaa', _('Allow IPv6 (AAAA)'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Flag, 'allow_private', _('Allow Private IP (Rebind Exempt)'));
		o.modalonly = true;
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Value, 'remark', _('Remark'));
		o.placeholder = _('Optional note');
		o.optional = true;
		o.modalonly = true;

		return m.render().then(node => nx.page('rules', [node]));
	}
});
