#!/usr/bin/env node
'use strict';
/* Only trusted, pinned source trees. Render the actual LuCI and Vantage .ut
 * files with Vantage's test renderer. All RPC, UCI, login and save replies
 * are synthetic. Do not serve a checkout or an arbitrary filesystem path. */
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const project = path.resolve(__dirname, '../..');
const src = path.resolve(process.argv[2]);
const stock = process.argv.includes('--stock');
const hostName = stock ? 'Lantern' : 'XWRT';
const before = process.argv.includes('--before');
const dev = process.argv.includes('--dev');
const en = process.argv.includes('--en');
if (before && !stock) throw new Error('Use --stock with --before');
const core = path.join(src, stock ? 'stock' : 'assembled/feeds/luci');
const up = path.join(src, 'vantage');
const variant = before ? up : dev ? path.join(project, 'upstream/vantage') : path.join(src, stock ? 'patched' : 'assembled/feeds/vantage');
const theme = path.join(variant, 'luci-theme-vantage');
const dashboard = path.join(variant, 'luci-app-vantage');
const { Engine } = require(path.join(up, 'dev/replay/ut'));
const { handleUbus, makeFixtures } = require(path.join(up, 'dev/e2e/harness'));
const { sfh, lmoEntries, translationsJs } = require(path.join(up, 'dev/i18n/catalog'));
const port = Number(process.env.PORT || (stock ? 18741 : 18742));
let origin;
const script = '/cgi-bin/luci';
const base = path.join(core, 'modules/luci-base');
const status = path.join(core, 'modules/luci-mod-status');
const packages = [theme, dashboard, base, status, ...['libs/luci-lib-uqr', 'modules/luci-mod-network', 'modules/luci-mod-system',
	'applications/luci-app-firewall', 'protocols/luci-proto-ipv6'].map(p => path.join(core, p))];
if (!stock) packages.unshift(path.join(src, 'mosdns/luci-app-mosdns'),
	...fs.readdirSync(path.join(project, 'packages')).filter(p => /^luci-app-(onboarding|v6dns-policy|novax-fanctrl|novax-devices)$/.test(p))
		.map(p => path.join(project, 'packages', p)));
const templates = packages.map(d => path.join(d, 'ucode/template'));
const installed = !stock && process.env.XWRT_MT_WWW;
const roots = installed ? [fs.realpathSync(installed)] : packages.map(d => path.join(d, 'htdocs'));
let noPassword = false;
const engine = new Engine(templates, {}, { 'luci.core': { getuid: () => 0, getspnam: () => ({ pwdp: noPassword ? '' : 'set' }) } });
const pairs = [], tree = { children: {} }, pages = {};
function add(route, spec) {
	let cur = tree;
	for (const segment of route.split('/'))
		cur = cur.children[segment] ||= { children: {}, satisfied: true };
	pages[route] = Object.assign(cur, spec);
}
const entries = dir => fs.existsSync(dir) ? fs.readdirSync(dir) : [];
const read = f => fs.readFileSync(f, 'utf8');
for (const pkg of packages) {
	const po = path.join(pkg, 'po/zh_Hans');
	for (const name of entries(po).filter(f => f.endsWith('.po') && !en))
		pairs.push(...lmoEntries(read(path.join(po, name))));
	const menus = path.join(pkg, 'root/usr/share/luci/menu.d');
	for (const file of entries(menus).filter(f => f.endsWith('.json'))) {
		const menu = JSON.parse(read(path.join(menus, file)));
		for (const [route, spec] of Object.entries(menu)) {
			if (!spec.title || route.includes('*') || route === 'admin/status/dashboard') continue;
			if (['view', 'firstchild', 'template'].includes(spec.action?.type) || route === 'admin') add(route, spec);
		}
	}
}
// PassWall still serves Lua templates. Exercise a DOM fixture with the
// classes used by its node table. No Lua evaluation and no update scripts.
if (!stock) add('admin/services/passwall', { title: 'PassWall', order: 10, action: { type: 'view', path: 'example/passwall' } });
const dict = new Map(pairs);
const translations = translationsJs(pairs);
const trans = s => dict.get(sfh(s)) || s;
const aliases = { '/': stock ? 'admin/network/network' : 'admin/status/overview',
	'/login': 'login', '/setup': 'admin/system/onboarding', '/fan': 'admin/system/fanctrl',
	'/dns': 'admin/network/v6dns_policy/status',
	'/overrides': 'admin/network/v6dns_policy/overrides', '/whitelist': 'admin/network/v6dns_policy/whitelist',
	'/forwards': 'admin/network/v6dns_policy/forwards', '/interfaces': 'admin/network/network',
	'/wireless': 'admin/network/wireless', '/dhcp': 'admin/network/dhcp',
	'/mosdns': 'admin/services/mosdns/basic', '/passwall': 'admin/services/passwall',
	'/dashboard': 'admin/dashboard', '/system': 'admin/system/system', '/devices': 'admin/network/novax-devices' };
const mime = { '.js':'text/javascript', '.css':'text/css', '.svg':'image/svg+xml',
	'.png':'image/png', '.woff2':'font/woff2', '.json':'application/json' };
function asset(name) {
	if (!/^\/luci-static\/[a-zA-Z0-9._/-]+$/.test(name) || name.includes('..')) return;
	if (!stock) {
		if (!installed && dev && name === '/luci-static/resources/view/status/index.js') return path.join(project, 'luci/overview.js');
		if (name === '/luci-static/resources/view/example/passwall.js') return path.join(__dirname, 'passwall.js');
	}
	for (const dir of roots) {
		const f = path.join(dir, name);
		if (fs.existsSync(f) && fs.statSync(f).isFile() && fs.realpathSync(f).startsWith(fs.realpathSync(dir) + path.sep))
			return f;
	}
}
const state = { tick: 1 };
let phase = 'idle', samples = 0, uiMode = 'dhcp', scenario = new URLSearchParams(), busyReads = 0;
let clients;
function resetClients() {
	clients = JSON.parse(read(path.join(project,'tests/novax-devices.json')));
	if (scenario.has('absent')) {
		clients.proxy = { installed:false, issue:'absent', active:false, nodes:[] };
		for (const dev of clients.devices) dev.policy = {choice:'inherit', issue:'absent'};
	}
}
function clientReply(method, args) {
	if (method === 'list') return clients;
	if (method === 'progress') return {phase:clients.phase};
	const d = clients.devices.find(dev => dev.id === args.id && dev.mac === args.mac);
	if (!d || scenario.has('readonly')) return {ok:false, error:'identity'};
	if (method === 'rename' && args.before === (d.alias || '')) {
		d.alias = args.value;
		return {ok:true};
	}
	if (method === 'policy' && args.before === d.policy.choice) {
		// In this fixture an attempted direct route can always be rolled back.
		const restore = scenario.has('restore') && args.choice === 'direct';
		clients.phase = restore ? 'restored' : 'applied';
		if (!restore) d.policy.choice = args.choice;
		return {ok:true};
	}
	return {ok:false, error:'changed'};
}
const uci = {
	system: { system: ['system', { hostname:hostName, timezone:'UTC', zonename:'UTC' }] },
	network: { lan: ['interface', { proto:'static', device:'br-lan', ipaddr:'192.0.2.1', netmask:'255.255.255.0' }],
		wan:['interface', { proto:'dhcp', device:'eth1' }], lanbridge:['device', { name:'br-lan', type:'bridge', ports:['lan1','lan2'] }] },
	wireless: { radio0:['wifi-device',{ type:'mac80211', channel:'6', band:'2g', htmode:'HE20', country:'AU' }],
		radio1:['wifi-device',{ type:'mac80211', channel:'36', band:'5g', htmode:'HE80', country:'AU' }],
		example24:['wifi-iface',{ device:'radio0', network:'lan', mode:'ap', ssid:'Studio 2.4', encryption:'sae' }],
		example5:['wifi-iface',{ device:'radio1', network:'lan', mode:'ap', ssid:'Studio 5', encryption:'sae' }] },
	dhcp: { main:['dnsmasq',{ domainneeded:'1', localise_queries:'1', local:'/lan/', domain:'lan', rebind_protection:'1', cachesize:'1000' }],
		lan:['dhcp',{ interface:'lan', start:'100', limit:'100', leasetime:'12h' }],
		doc:['host',{ name:'example', mac:['02:00:5e:00:53:11'], ip:'192.0.2.11' }] },
	firewall: { default:['defaults',{ input:'REJECT', output:'ACCEPT', forward:'REJECT' }],
		lan:['zone',{ name:'lan', network:['lan'], input:'ACCEPT', output:'ACCEPT', forward:'ACCEPT' }],
		wan:['zone',{ name:'wan', network:['wan'], masq:'1', input:'REJECT', output:'ACCEPT', forward:'REJECT' }] },
	mosdns: { config:['mosdns',{ enabled:'1', listen_port:'5335', configfile:'/var/etc/mosdns.yaml' }] },
	v6dns_policy: { global:['global',{ enabled:'1', hijack_dns53:'1', block_dot853:'0' }],
		doc:['override',{ enabled:'1', match_type:'full', domain:'media.example.org', record_type:'AAAA', target_ip:'2001:db8:1234:2345:3456:4567:5678:6789' }],
		foo:['forward',{ enabled:'1', match_type:'domain', domain:'example.net', target_type:'domestic_doh', allow_aaaa:'1', remark:'Lab' }],
		bar:['whitelist_domain',{ enabled:'1', match_type:'domain', domain:'example.org', remark:'Lab' }],
		baz:['whitelist_ip6',{ enabled:'1', cidr:'2001:db8:0:1:2345:6789:8765:4321/128', remark:'Lab' }] },
	vantage_theme: { appearance: ['appearance', {}] }
};
function config(name) {
	return Object.fromEntries(Object.entries(uci[name] || {}).map(([id,[type,fields]],i) =>
		[id, { ...fields, '.name':id, '.type':type, '.index':i, '.anonymous':false }]));
}
function response(req) {
	const [sid,obj,method,args = {}] = req.params || [];
	const reply = (v,code=0) => ({ jsonrpc:'2.0', id:req.id, result:[code,v] });
	if (req.method === 'list') return { jsonrpc:'2.0', id:req.id, result:{} };
	const fx = makeFixtures(state, {});
	const wifi = !scenario.has('x86');
	if (obj === 'luci.novax_devices' && !stock && clients) return reply(clientReply(method,args));
	if (obj === 'luci.onboarding') {
		if (method === 'overview') {
			samples++;
			return reply({ model:wifi?'Example Board':'Generic x86_64', release:'25.12-SNAPSHOT',
				kernel:'6.12.118', uptime:198000, memory:{total:536870912,available:316669952}, load:[16900,14500,13620],
				busy:97000+39*samples,total:480000+400*samples,frequency:wifi?1300000:0,leases:12,connections:438,
				wan:!scenario.has('offline'),ipv6:true,protocol:uiMode,wifi,fan:wifi && !scenario.has('nofan'),dns:true,proxy:false,
				proxy_required:scenario.has('waiting'),has_ppe:wifi,ppe:wifi && args.ppe ? ['PPE0 41','PPE1 23'] : [] });
		}
		if (method === 'get_state' && busyReads > 0) {
			busyReads--;
			return reply({ok:false, error:'busy'});
		}
		if (method === 'get_state') return reply({ completed:scenario.has('done'),platform:{has_wifi:wifi},wan:scenario.has('fixed') ?
			{mode:'static',proto:'static',static_ip:'198.51.100.2',static_netmask:'255.255.255.0',
				static_gateway:'198.51.100.1',static_dns:['192.0.2.53','192.0.2.54']} : {mode:uiMode},
			passwall:{installed:true,enabled:phase==='running'||phase==='enabled'},wifi:{ssid:'Studio-5G',ssid_2g:'Studio-2G',countries:['AU','CN','DE','FR','GB','JP','US'],
				has_key:wifi && scenario.has('done'), mlo_enabled:scenario.has('mlo'),
				width:scenario.has('done') ? {requested:'EHT160', actual:'EHT80', actual_channel:149, mode:'auto', reason:'acs'} : {disabled:true},
				radios:wifi?[{name:'radio0',band:'2g',country:'CN'},{name:'radio1',band:'5g',country:'CN'}]:[] } });
		if (method === 'tune_wifi') return reply({ok:true, changed:false, reason:args.width === 'auto' ? 'busy' : 'manual',
			width:args.width === '160' ? 'EHT160' : 'EHT80'});
		if (method === 'scan_wifi' && scenario.has('scan')) {
			const phase = scenario.get('scan');
			return reply(phase === 'empty' ? {ok:true, results:[]} : {ok:false, error:phase});
		}
		if (method === 'scan_wifi') return reply({ok:true,results:[{ssid:'Lab',band:'5g',radio:'radio1',signal:-53,encryption:'sae-mixed'}]});
		if (method === 'apply' && scenario.has('fixed') && (!args.keep_static_dns || args.static_dns !== '192.0.2.53 192.0.2.54'))
			return reply({ok:false, error:'address'});
		if (method === 'apply') { phase='applied'; uiMode=args.wan_mode || 'dhcp'; return reply({ok:true,wifi_changed:wifi}); }
		if (method === 'check_network') phase=scenario.has('offline')?'offline':'ready';
		if (method === 'subscribe_passwall') phase=scenario.get('import') || (scenario.has('fail')?'import_failed':'enabled');
		if (method === 'progress') {
			const result = reply({phase,count:phase==='enabled'?3:0});
			if (phase === 'running') phase = scenario.get('resume');
			return result;
		}
		return reply({ok:true});
	}
	if (obj === 'luci.novax_fanctrl' || obj === 'luci.v6dns_policy') {
		if (method === 'status') return reply({status:scenario.has('pwmerror')?'pwm_error':scenario.has('safety')?'safe_critical':'auto',cpu_temp:scenario.has('safety')?90:56,wifi_temp:62,phy_temp:55,pwm_percent:scenario.has('safety')?100:36,target_percent:scenario.has('safety')?100:36,rpm:scenario.has('safety')?4200:1640,
			config:{enabled:true,mode:'auto',start_temp:52,mid_temp:62,wall_temp:74,critical_temp:82,hysteresis:3,start_percent:25,mid_percent:55,max_percent:100,manual_percent:40,poll_interval:2},
			mosdns_running:true,mosdns_listening:true,mosdns_port:5335,static_set:{count:1,entries:['2001:db8::/32']},dyn_set:{count:0},last_apply:'14:26'});
		if (method === 'dig_test') return reply({ok:true,port53:{A:['192.0.2.4'],AAAA:['2001:db8:2234:5487:1234:5472:3456:7788']},port5335:{A:['192.0.2.4']}});
		return reply({ok:true});
	}
	if (obj === 'system' && method === 'board') return reply({ ...fx.board,hostname:hostName,model:'Example Board', release:{...fx.board.release, version:'25.12'} });
	if (obj === 'luci' && method === 'getFeatures') return reply({ipv6:true, dnsmasq:{dhcp:true,dhcpv6:true},hostapd:{sae:true},wpasupplicant:{sae:true},firewall4:true});
	if (obj === 'luci' && method === 'getTimezones') return reply({UTC:{tzstring:'UTC'}});
	if (obj === 'network' && method === 'get_proto_handlers') return reply({dhcp:{},static:{}});
	if (obj === 'network.interface' && method === 'dump') return reply({interface:fx.ifaces.filter(v => v.interface in uci.network)});
	if (obj === 'luci-rpc' && method === 'getNetworkDevices') {
		const devs = {};
		for (const [name,dev] of Object.entries(fx.devs)) devs[name] = {...dev, name, flags:{up:true,running:true},link:{speed:1000,duplex:'full'},stats:dev.statistics};
		return reply(devs);
	}
	if (obj === 'luci-rpc' && method === 'getWirelessDevices') {
		const data = {};
		for (const [i,key] of ['radio0','radio1'].entries()) {
			const name = i?'example5':'example24', iface = 'wlan'+i, fields = uci.wireless[name][1];
			data[key] = {up:true, config:uci.wireless[key][1], iwinfo:{hwmodes:['ax'],htmodes:['HE20','HE80'],hardware:{name:'Example Wi-Fi 6'}},
				interfaces:[{ section:name,ifname:iface,config:fields,iwinfo:{ssid:fields.ssid,channel:i?36:6,frequency:i?5180:2437,
					hwmodes:['ax'],mode:'Master',txpower:18,bssid:'02:00:5E:00:53:0'+i,signal:-52,noise:-93,bitrate:720000,quality:55,quality_max:70,
					encryption:{ enabled:true,wpa:[3],authentication:['sae'],ciphers:['ccmp'] }}}]};
		}
		return reply(data);
	}
	if (obj === 'uci') {
		if (method === 'get') return reply({values:config(args.config)});
		if (method === 'changes') return reply({changes:{}});
		if (method === 'add') return reply({section:'demo'});
		return reply({});
	}
	if (obj === 'luci.mosdns') return reply({version:'v5'});
	if (obj === 'service') return reply({mosdns:{instances:{mosdns:{running:true}}}});
	if (obj === 'file' && method === 'list') return reply({entries:[]});
	if (obj === 'file' && method === 'read' && args.path !== '/proc/stat') return reply({data:''});
	const r = handleUbus(req, state, {});
	return r.result?.[0] === 4 ? reply({}) : r;
}
function page(route,url) {
	scenario = url.searchParams;
	busyReads = Number(scenario.get('setupBusy'));
	phase = scenario.has('resume') ? 'running' : 'idle';
	if (!stock && route === 'admin/network/novax-devices') resetClients();
	uiMode = 'dhcp';
	noPassword = scenario.has('noPassword');
	const login = route === 'login';
	const seg = route.split('/');
	const dispatched = scenario.has('readonly') ? { ...pages[route], readonly:true } : pages[route];
	const lang = en ? 'en' : 'zh-cn';
	const env = {
		theme:'vantage', media:'/luci-static/vantage', resource:'/luci-static/resources', pkgs_update_time:1,
		xwrt_assets:'0'.repeat(40) + '-1',
		ctx:{authsession:login ? null : 'demo',authtoken:'demo',request_path:seg,path:seg,authacl:{},authuser:'demo'},
		dispatcher:{ lang, build_url:(...parts) => [script,...parts].join('/'), rollback_pending:()=>null,lookup:p=>!!pages[p] },
		version:{distname:stock?'OpenWrt':'XWRT',distversion:'25.12',luciname:'LuCI',luciversion:'25.12'},
		http:{ getenv:k=>({SCRIPT_NAME:script,PATH_INFO:'/'+route,DOCUMENT_ROOT:'/www'})[k], formvalue:k=>scenario.get(k), prepare_content(){} },
		uci:{ get:()=>null, get_all:()=>null, foreach(){}, get_first:()=>hostName },
		ubus:{call:()=>({rootfs_type:scenario.has('recovery')?'initramfs':'squashfs'})},
		config:{main:{},apply:{}}, dispatched, _:trans
	};
	if (login) return engine.render('themes/vantage/sysauth',env,{duser:'root',fuser:scenario.has('error')?'invalid':null});
	const action = dispatched.action;
	const view = action.path;
	if (action.type === 'template' && engine.exists(action.path)) return engine.render(action.path, env);
	return engine.render('view', env,{view});
}
const server = http.createServer(async (req,res)=>{
	function send(code,body,type='text/plain') {
		res.writeHead(code,{'Content-Type':type+'; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff',
			'Content-Security-Policy':"default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; script-src 'self' 'unsafe-inline' 'unsafe-eval'; form-action 'self'; frame-ancestors 'none'"});
		res.end(body);
	}
	const json = v => send(200,JSON.stringify(v),'application/json');
	try {
		if (req.headers.host !== new URL(origin).host || (req.headers.origin && req.headers.origin !== origin)) return send(403,'Forbidden');
		const url = new URL(req.url,origin), p = url.pathname;
		if (p.startsWith('/luci-static/')) {
			const file = asset(p);
			if (!file || !mime[path.extname(file)]) return send(404,'Missing');
			return send(200,fs.readFileSync(file),mime[path.extname(file)]);
		}
		if (p.startsWith(script+'/admin/translations/')) return send(200,translations,'text/javascript');
		if (p === script+'/admin/menu') return json(tree);
		if (p.startsWith('/ubus/') || p.startsWith(script+'/admin/ubus')) {
			let raw = '';
			for await (const chunk of req) {
				raw += chunk;
				if (raw.length > 262144) return send(413,'Too long');
			}
			const body = JSON.parse(raw);
			return json(Array.isArray(body) ? body.map(response) : response(body));
		}
		if (p.startsWith(script+'/admin/uci/')) return json({});
		if (p.startsWith('/cgi-bin/cgi-')) return send(200,'');
		const route = aliases[p] || (p.startsWith(script+'/') ? p.slice(script.length+1) : '');
		function redirect(to) { res.writeHead(303, {Location:to+url.search+url.hash}); res.end(); }
		if (route === 'login' && req.method === 'POST') return redirect('/');
		if (route === 'admin/logout') return redirect('/login');
		if (route === 'admin' || p === script || p === script+'/') return redirect('/');
		if (route !== 'login' && !pages[route]) return send(404,'No fixture for this page');
		if (route !== 'login' && aliases[p]) return redirect(script+'/'+route);
		if (pages[route]?.action?.type === 'firstchild') {
			const children = pages[route].children;
			const first = Object.keys(children).sort((a,b)=>(children[a].order||100)-(children[b].order||100))[0];
			if (!first) return send(404,'No fixture');
			return redirect(script+'/'+route+'/'+first);
		}
		return send(200,page(route,url),'text/html');
	} catch(e) { console.error(e.message.replaceAll(src,'[sources]').replaceAll(project,'[project]')); send(500,'Fixture failed'); }
});
server.listen(port,'127.0.0.1',()=>{
	origin = 'http://127.0.0.1:' + server.address().port;
	console.log(origin, stock?'OpenWrt':'XWRT',before?'baseline':'preview');
});
