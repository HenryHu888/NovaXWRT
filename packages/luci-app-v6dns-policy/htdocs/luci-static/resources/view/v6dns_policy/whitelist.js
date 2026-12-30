'use strict';
'require view';
'require form';
'require novax as nx';

return view.extend({
	render: function() {
		const m = new form.Map('v6dns_policy', _('IPv6 Access & Resolution Whitelist'),
			nx.t('在「终端设备」中允许访问白名单外目标的设备也可解析其他域名的 AAAA。白名单内，公网 IPv6 设备可获取 A 和 AAAA，普通设备优先使用 A，仅在没有 A 时使用 FakeIP。强制 IPv6 后，前者只获取 AAAA，后者使用 FakeIP，均不回退 IPv4。',
				'Devices with extended IPv6 access can also resolve unlisted AAAA records. For listed domains, public IPv6 devices receive A and AAAA. Other devices use FakeIP only when A is absent. Force IPv6 requires AAAA or FakeIP respectively, with no IPv4 fallback.'));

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
		o.description = nx.t('使用独立 DoH 时，请填写实际访问的完整主机名。XWRT 自动放行它解析到的公网 IPv6 地址。', 'For independent DoH, enter the full hostname you connect to. XWRT allows the public IPv6 addresses it resolves for that name.');
		o.placeholder = 'service.example.internal';
		o.datatype = 'hostname';
		o.rmempty = false;

		o = s1.option(form.Flag, 'force_ipv6', _('Force IPv6'));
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
