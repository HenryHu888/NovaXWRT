'use strict';
'require view';
'require form';

return view.extend({
	render: function() {
		const m = new form.Map('v6dns_policy', _('IPv6 Access & Resolution Whitelist'),
			_('By default, all non-whitelisted AAAA queries are answered with RCODE 0 empty replies and outbound LAN->WAN IPv6 is rejected. Add allowed domains or static destination IPv6/CIDR prefixes below.'));

		const s1 = m.section(form.GridSection, 'whitelist_domain', _('Table A — Whitelisted IPv6 Domains'));
		s1.addremove = true;
		s1.anonymous = true;
		s1.sortable = true;

		let o;
		o = s1.option(form.Flag, 'enabled', _('Enable'));
		o.default = '1';
		o.editable = true;
		o.rmempty = false;

		o = s1.option(form.ListValue, 'match_type', _('Match Type'));
		o.value('domain', _('Domain suffix (domain)'));
		o.value('full', _('Exact domain (full)'));
		o.default = 'domain';
		o.rmempty = false;

		o = s1.option(form.Value, 'domain', _('Domain'));
		o.placeholder = 'service.example.internal';
		o.datatype = 'hostname';
		o.rmempty = false;

		o = s1.option(form.Flag, 'force_ipv6', _('Force IPv6 (Block A Record)'),
			_('Default unchecked. When enabled, A queries return RCODE 0 empty answer so ULA LAN clients always prefer IPv6 instead of falling back to IPv4 per RFC 6724.'));
		o.default = '0';
		o.editable = true;
		o.rmempty = false;

		o = s1.option(form.Value, 'remark', _('Remark'));
		o.placeholder = _('Optional note');
		o.optional = true;

		const s2 = m.section(form.GridSection, 'whitelist_ip6', _('Table B — Static Allowed Destination IPv6 / CIDR'));
		s2.addremove = true;
		s2.anonymous = true;
		s2.sortable = true;

		o = s2.option(form.Flag, 'enabled', _('Enable'));
		o.default = '1';
		o.editable = true;
		o.rmempty = false;

		o = s2.option(form.Value, 'cidr', _('Destination IPv6 or CIDR'),
			_('Directly populated into firewall4 set @ipv6_allow_static (e.g. 2001:db8::/32 or 2001:db8::1).'));
		o.placeholder = '2001:db8::/32';
		o.datatype = 'cidr6';
		o.rmempty = false;

		o = s2.option(form.Value, 'remark', _('Remark'));
		o.placeholder = _('Optional note');
		o.optional = true;

		return m.render();
	}
});
