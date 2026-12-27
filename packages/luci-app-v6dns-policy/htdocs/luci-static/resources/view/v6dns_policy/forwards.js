'use strict';
'require view';
'require form';
'require validation';
'require novax as nx';

return view.extend({
	render: function() {
		const m = new form.Map('v6dns_policy', _('Custom DNS Forwards'),
			nx.t('自定义转发只选择解析线路。IPv6 权限由白名单统一管理。',
				'Forwarding selects the DNS upstream. The whitelist controls IPv6 access.'));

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
			if (v.length > 253 || !/^[A-Za-z0-9_-]{1,63}(\.[A-Za-z0-9_-]{1,63})*\.?$/.test(v))
				return _('Only letters, digits, dots, underscores, and hyphens are allowed');
			return true;
		};

		o = s.option(form.ListValue, 'target_type', _('Forward Target'));
		o.value('custom', _('Custom Upstream DNS'));
		o.value('domestic_doh', _('Force Direct Domestic DoH'));
		o.value('passwall_proxy', _('Force PassWall Proxy DNS'));
		o.default = 'domestic_doh';
		o.rmempty = false;

		o = s.option(form.Value, 'upstream', _('Custom Upstream Address'));
		o.placeholder = 'https://223.5.5.5/dns-query';
		o.depends('target_type', 'custom');
		o.rmempty = false;
		o.validate = function(sid, value) {
			const parts = value.trim().match(/^https:\/\/([a-zA-Z0-9.-]+|\[[a-fA-F0-9:]+\])(?::([1-9][0-9]{0,4}))?\/[a-zA-Z0-9_~.%/+-]+$/);
			if (!parts || (parts[2] && +parts[2] > 65535) || /%(?![0-9a-f]{2})/i.test(value))
				return _('Invalid DNS upstream');
			const host = parts[1].toLowerCase().replace(/^\[|\]$/g, '');
			if (validation.parseIPv4(host) || validation.parseIPv6(host)) return true;
			if (host.length > 253 || !/[a-z]/.test(host) || /(^|\.)-|-(\.|$)/.test(host) || !/^[a-z0-9-]{1,63}(\.[a-z0-9-]{1,63})*$/.test(host))
				return _('Invalid DNS upstream');
			const dial = this.section.getUIElement(sid, 'dial_ip')?.getValue() || '';
			return !!(validation.parseIPv4(dial) || validation.parseIPv6(dial)) ||
				nx.t('域名上游需要指定连接 IP。', 'Supply a dial IP for a hostname.');
		};

		o = s.option(form.Value, 'dial_ip', nx.t('DoH 连接 IP', 'DoH dial IP'),
			nx.t('仅域名型 HTTPS 上游需要。证书仍按域名验证。', 'Required for HTTPS hostnames. TLS verifies the URL host.'));
		o.depends('target_type', 'custom');
		o.datatype = 'ipaddr("nomask")';
		o.placeholder = '192.0.2.53';
		o.modalonly = true;
		o.rmempty = true;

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
