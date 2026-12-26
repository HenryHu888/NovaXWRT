'use strict';
'require view';
'require form';
'require novax as nx';

return view.extend({
	render: function() {
		const m = new form.Map('v6dns_policy', _('IPv6 Access & Resolution Whitelist'),
			nx.t('启用域名并保存应用后允许查询 AAAA。强制 IPv6 会额外屏蔽 A 记录。',
				'Enable a domain and Save & Apply to allow AAAA. Force IPv6 also suppresses A records.'));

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
		o.modalonly = true;
		o.value('domain', _('Domain suffix (domain)'));
		o.value('full', _('Exact domain (full)'));
		o.default = 'domain';
		o.rmempty = false;

		o = s1.option(form.Value, 'domain', _('Domain'));
		o.placeholder = 'service.example.internal';
		o.datatype = 'hostname';
		o.rmempty = false;

		o = s1.option(form.Flag, 'force_ipv6', _('Force IPv6 (Block A Record)'));
		o.default = '0';
		o.editable = true;
		o.rmempty = false;

		o = s1.option(form.Value, 'remark', _('Remark'));
		o.placeholder = _('Optional note');
		o.optional = true;
		o.modalonly = true;

		const s2 = m.section(form.GridSection, 'whitelist_ip6', _('Table B — Static Allowed Destination IPv6 / CIDR'));
		s2.addremove = true;
		s2.anonymous = true;
		s2.sortable = true;

		o = s2.option(form.Flag, 'enabled', _('Enable'));
		o.default = '1';
		o.editable = true;
		o.rmempty = false;

		o = s2.option(form.Value, 'cidr', _('Destination IPv6 or CIDR'));
		o.placeholder = '2001:db8::/32';
		o.datatype = 'or(ip6addr,cidr6)';
		o.rmempty = false;

		o = s2.option(form.Value, 'remark', _('Remark'));
		o.placeholder = _('Optional note');
		o.optional = true;
		o.modalonly = true;

		return m.render().then(node => nx.page('rules', [node]));
	}
});
