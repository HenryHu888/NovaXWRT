'use strict';
'require rpc';
'require baseclass';

const callCheckOnboarding = rpc.declare({
	object: 'luci.onboarding',
	method: 'check',
	expect: {}
});

return baseclass.extend({
	__init__: function() {
		try {
			const sid = L.env && L.env.sessionid;
			if (!sid || sid === '00000000000000000000000000000000')
				return;

			const dp = Array.isArray(L.env && L.env.dispatchpath) ? L.env.dispatchpath : [];
			if (dp[0] !== 'admin')
				return;

			const joined = dp.join('/');
			if (joined === 'admin/onboarding' || joined === 'admin/system/onboarding')
				return;

			if (window.location && window.location.pathname &&
				window.location.pathname.indexOf('/onboarding') !== -1)
				return;

			if (window.sessionStorage &&
				window.sessionStorage.getItem('novax_setup_checked') === '1')
				return;

			callCheckOnboarding().then(function(res) {
				if (res?.completed === true)
					window.sessionStorage.setItem('novax_setup_checked', '1');
				else if (res?.completed === false)
					window.location.replace(L.url('admin/onboarding'));
			}).catch(function() {});
		} catch (e) {}
	}
});
