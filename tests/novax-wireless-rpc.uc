// Fixture for the wizard RPC. This cursor and all service calls are in memory.
let wifi = {
	radio0: { '.type': 'wifi-device', type: 'mtwifi', band: '2g', disabled: '1', htmode: 'EHT20' },
	radio1: { '.type': 'wifi-device', type: 'mtwifi', band: '5g', disabled: '1', htmode: 'EHT80' }
};
let data = { wireless: wifi, onboarding: { config: { completed: '0' } }, network: { lan: {} } };
let launched = [], replies = [], queue = [];
function cursor() {
	return {
		get: (cfg, sid, key) => data[cfg]?.[sid]?.[key],
		set: (cfg, sid, key, v) => {
			if (v == null) data[cfg][sid] = { '.type': key };
			else data[cfg][sid][key] = v;
			return true;
		},
		delete: (cfg, sid, key) => { if (key) delete data[cfg][sid][key]; else delete data[cfg][sid]; return true; },
		foreach: (cfg, kind, cb) => {
			for (let sid, row in data[cfg]) if (row['.type'] == kind) cb({ ...row, '.name': sid });
		},
		load: () => true, commit: () => true, changes: () => ({})
	};
}
function launch(action) { push(launched, action); return { ok: true }; }
function access(path) { return false; }
function network_setup(c, a) {}
function set_root_password(p) { return { ok: true }; }
function readfile(path) { return '{"COUNTRY_REGIONS":{"CN":[1,0],"DB":[0,0]}}'; }
function stat() { return {}; }
function task(fn, reply) { push(queue, () => reply(fn())); return { finished: () => false }; }
function connect(path, timeout) {
	return { call: (obj, method, params) => {
		switch (method) {
		case 'status': return { radio1: { interfaces: [ { ifname: 'rax0', config: { mode: 'ap' } } ] } };
		case 'info': return { frequency: 5180, channel: 36, htmode: 'EHT80', htmodes: [ 'EHT80', 'EHT160' ], country: 'CN' };
		case 'freqlist': return { results: map([36,40,44,48,52,56,60,64], ch => ({ channel: ch, mhz: 5000 + 5 * ch })) };
		case 'survey': return { results: [] };
		}
		die('unexpected live query');
	}, disconnect: () => true };
}
function exercise(methods) {
	let defaults = { wan_mode: 'dhcp', wifi_profile: 'split', wifi_width: 'auto', country: 'CN',
		wifi_password: 'offline-demo', admin_password: 'offline-demo', wifi_ssid: 'Lab-5', wifi_ssid_2g: 'Lab-2',
		wifi_iot_enabled: true, wifi_iot_ssid: 'Lab-IoT' };
	let apply = (opts) => methods.apply.call({ args: { ...defaults, ...opts } });
	assert(!apply({ country: 'DB' }).ok && !apply({ wifi_password: '' }).ok, 'secure defaults');
	assert(apply({}).ok && wifi.radio1.htmode == 'EHT160' && wifi.radio0.htmode == 'EHT20', 'initial split');
	assert(wifi.novax_iot.encryption == 'psk2' && wifi.default_radio1.encryption == 'sae-mixed', 'split security');
	let saved = sprintf('%J', wifi.default_radio1);
	wifi.radio1.channel = '149';
	function request(width) {
		let req = { args: { width }, defer: () => true, reply: res => push(replies, res) };
		assert(methods.tune_wifi.call(req) && length(queue) == 1, 'defer sample');
		assert(methods.tune_wifi.call(req).error == 'busy', 'bound concurrent sampling');
		shift(queue)();
		return shift(replies);
	}
	let reply = request('160');
	assert(reply.ok && reply.reason == 'primary' && wifi.radio1.htmode == 'EHT80' && wifi.radio1.channel == '149', 'manual channel');
	assert(request('auto').ok && wifi.radio1.htmode == 'EHT160' && wifi.radio1.channel == 'auto', 'driver ACS');
	let count = length(launched);
	assert(!request('auto').changed && length(launched) == count, 'no repeat reload');
	assert(apply({ wifi_profile: 'keep', wifi_width: '80' }).ok && wifi.radio1.htmode == 'EHT80', 'full form');
	assert(sprintf('%J', wifi.default_radio1) == saved, 'unchanged credentials');
	assert(apply({ wifi_profile: 'mlo', wifi_width: 'keep', wifi_iot_enabled: false }).ok, 'MLO');
	assert(wifi.default_mlo.encryption == 'sae' && wifi.default_mlo.ieee80211w == '2' && !wifi.default_radio1, 'WPA3 MLO');
	assert(apply({ wan_mode: 'wisp', wisp_radio: 'radio1', wisp_ssid: 'Lab', wisp_key: 'offline-demo',
		wisp_encryption: 'psk2', wifi_width: '160' }).ok && data.onboarding.config.width_reason == 'relay', 'shared uplink');
	print('PASS wizard initial split, deferred radio read, preserve channel, no repeat reload, full form, WPA2, WPA3 and WISP\n');
}
