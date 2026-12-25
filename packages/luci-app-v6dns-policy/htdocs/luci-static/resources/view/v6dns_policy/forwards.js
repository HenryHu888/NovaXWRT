'use strict';
'require view';
'require form';

return view.extend({
	render: function() {
		const m = new form.Map('v6dns_policy', _('Custom DNS Forwards'),
			_('Route specific domains to a custom upstream DNS server, direct domestic DoH, or PassWall SOCKS5 proxy DNS.'));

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

		o = s.option(form.Value, 'upstream', _('Custom Upstream Address'),
			_('Examples: 10.0.0.53:53, [fd00:3600:be::1]:53, https://223.5.5.5/dns-query'));
		o.placeholder = '10.0.0.53:53';
		o.depends('target_type', 'custom');
		o.rmempty = true;

		o = s.option(form.Flag, 'allow_aaaa', _('Allow IPv6 (AAAA)'),
			_('Permit AAAA resolution for matched domains and dynamically add resolved IPv6 /128 addresses to @ipv6_allow_dyn.'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Flag, 'allow_private', _('Allow Private IP (Rebind Exempt)'),
			_('Automatically sync domain to dnsmasq rebind_domain so private/WireGuard internal addresses are accepted.'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Value, 'remark', _('Remark'));
		o.placeholder = _('Optional note');
		o.optional = true;

		return m.render();
	}
});
