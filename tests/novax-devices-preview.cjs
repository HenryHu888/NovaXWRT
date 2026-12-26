// Offline Chromium preview. Supply the locked LuCI style directory as argv[2].
// Network requests are intercepted. No login, host bridge or router is used.
const { chromium } = require('playwright');
const fs = require('fs'), path = require('path'), assert = require('node:assert/strict');
const root = path.join(__dirname, '..');
const read = file => fs.readFileSync(path.resolve(root, file), 'utf8');
const theme = path.resolve(process.argv[2]);
const evidence = path.resolve(process.argv[3] || 'evidence');
const dir = 'packages/luci-app-novax-devices/htdocs/luci-static/resources/view/novax_devices/';
const onboarding = 'packages/luci-app-onboarding/htdocs/luci-static/resources/';
const setup = read(onboarding + 'view/onboarding/index.js');
const nxSource = read(onboarding + 'novax.js'), devices = read(dir + 'index.js');
const dataset = JSON.parse(read('tests/novax-devices.json'));
const css = read(dir + 'index.css');
const assets = { '/cascade.css': read(theme + '/cascade.css'), '/mobile.css': read(theme + '/mobile.css'),
	'/view/novax_devices/index.css': css,
	'/novax.css': read(onboarding + 'novax.css') };
const base = '<!doctype html><html lang="zh-Hans"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">' +
	'<link rel="stylesheet" href="/cascade.css"><link rel="stylesheet" href="/mobile.css" media="(max-width:760px)">' +
	'<body class="lang_zh_Hans"><div id="maincontent" class="container"><div id="view"></div></div></body></html>';

function mount({ src, dataset, nxSource, wizard, dark, readonly, noPlugin }) {
	document.documentElement.dataset.darkmode = String(dark);
	const E = (tag, attrs = {}, children = []) => {
		const el = document.createElement(tag);
		for (const [k,v] of Object.entries(attrs)) {
			if (typeof v === 'function') el.addEventListener(k,v);
			else if (v != null) el.setAttribute(k,v);
		}
		for (const c of [].concat(children)) el.append(c);
		return el;
	};
	const L = { hasViewPermission: () => !readonly, resource: s => '/' + s, url: p => '/' + p };
	let phase = 'idle';
	if (noPlugin) {
		dataset.proxy = { installed: false, issue: 'absent', active: false, nodes: [] };
		for (const d of dataset.devices) d.policy = { choice: 'inherit', issue: 'absent' };
	}
	window.calls = [];
	window.snapshot = dataset;
	const rpc = { declare: spec => async (...args) => {
		window.calls.push(spec.method);
		if (spec.method === 'list') return structuredClone(dataset);
		if (spec.method === 'progress') return { phase };
		if (spec.method === 'policy') {
			const d = dataset.devices.find(d => d.id === args[0]);
			if (d.mac !== args[1] || d.policy.choice !== args[2]) return { ok:false, error:'changed' };
			phase = window.fail ? 'restored' : 'applied';
			if (!window.fail) d.policy.choice = args[3];
		}
		if (spec.method === 'rename') dataset.devices.find(d => d.id === args[0]).alias = args[3];
		if (spec.method === 'get_state') return { completed:true, platform:{has_wifi:true}, wan:{mode:'dhcp'},
			passwall:{installed:true}, wifi:{ has_key:true, ssid:'Lab-5G', ssid_2g:'Lab-2G', countries:['CN','DE','FR'],
				width:{ requested:'EHT160', actual:'EHT80', actual_channel:149, mode:'auto', reason:'acs' },
				radios:[{name:'radio0',band:'2g',country:'CN'},{name:'radio1',band:'5g',country:'CN'}]} };
		if (spec.method === 'tune_wifi') return {ok:true, changed:false, reason:args[0]==='auto'?'busy':'manual', width:'EHT80'};
		return {ok:true};
	}};
	const poll = { add: fn => { window.tick = fn; } };
	const baseclass = { extend: o => o };
	const nx = new Function('baseclass','L','E',nxSource)(baseclass,L,E);
	const view = new Function('view','nx','rpc','poll','ui','L','E',src)(baseclass,nx,rpc,poll,{},L,E);
	return view.load().then(async data => document.getElementById('view').append(await view.render(data)));
}

(async () => {
	fs.mkdirSync(evidence, { recursive:true });
	const browser = await chromium.launch({ executablePath:process.env.CHROME || undefined, headless:true });
	try {
		for (const [size, width, height] of [['desktop',1280,860], ['mobile',390,844]]) {
			const page = await browser.newPage({ viewport:{width,height}, screen:{width,height}, hasTouch:size==='mobile', reducedMotion:'reduce', locale:'zh-CN' });
			const errors = [];
			page.setDefaultTimeout(4500);
			page.on('pageerror', e => errors.push(e.message));
			await page.route('**/*', route => {
				const url = new URL(route.request().url()), resource = url.pathname;
				if (url.hostname !== 'preview.invalid') return route.abort();
				if (resource === '/') return route.fulfill({ contentType:'text/html; charset=utf-8', body:base });
				if (resource in assets) return route.fulfill({contentType:'text/css; charset=utf-8', body:assets[resource]});
				return route.abort();
			});
			async function load(opts = {}) {
				await page.goto('http://preview.invalid/');
				await page.evaluate(mount, {src:opts.wizard ? setup : devices, dataset, nxSource, ...opts});
				await page.waitForFunction(() => Array.from(document.querySelectorAll('link')).every(l => l.sheet));
			}
			async function shot(name) {
				await page.waitForTimeout(100);
				assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), 'horizontal overflow');
				await page.screenshot({path:path.join(evidence, 'devices-' + name + '-' + size + '.png')});
			}
			const byName = name => page.getByRole('button', {name,exact:true});
			const metrics = () => page.evaluate(() => {
				const visible = s => [...document.querySelectorAll(s)].filter(el => el.getClientRects().length);
				const list = visible('.nx-devices :is(button,input,select,td,th,table)');
				const outlined = list.filter(el => {
					const s = getComputedStyle(el);
					return ['Top','Bottom','Left','Right'].some(side => parseFloat(s['border'+side+'Width'])) ||
						s.boxShadow !== 'none' || s.backgroundImage.includes('gradient');
				});
				const size = sel => visible(sel).map(el => [getComputedStyle(el).fontSize, el.offsetHeight]);
				return { outlines:outlined.map(el => el.className || el.localName), select:size('select'),
					search:size('input[type=search]'), apply:size('.nd-editor .cbi-button-apply') };
			});
			await load();
			await shot('list');
			await byName('随身手机').click();
			const panel = page.locator('.nd-more:not([hidden])');
			assert.match(await panel.innerText(), /IAID 42/);
			assert.match(await panel.innerText(), /采样间无增量/);
			assert.match(await panel.innerText(), /32,000 B/);
			await shot('links');
			const light = await metrics();
			assert.deepEqual(light.outlines, []);
			assert.deepEqual(light.select[0], light.select[1]);
			assert.deepEqual(light.search[0], light.select[0]);
			assert.deepEqual(light.select[0], size === 'desktop' ? ['14px', 40] : ['16px', 44]);
			const choice = page.getByLabel('此设备分流', {exact:true});
			await choice.selectOption('route');
			await byName('应用策略').click();
			await page.waitForFunction(() => document.querySelector('.nd-more:not([hidden]) .nd-result').textContent.includes('已应用'));
			assert.deepEqual(await page.evaluate(() => window.snapshot.devices.slice(0,2).map(d => d.policy.choice)), ['route','direct']);
			await page.evaluate(() => { window.fail = true; document.documentElement.dataset.darkmode = 'true'; });
			await choice.selectOption('direct');
			await byName('应用策略').click();
			await page.waitForFunction(() => document.querySelector('.nd-more:not([hidden]) .nd-result').textContent.includes('恢复原配置'));
			assert.equal(await choice.inputValue(), 'route');
			await shot('restore');
			assert.deepEqual(await metrics(),light,'stable sizes in dark mode');
			console.log('Device controls', size, JSON.stringify(light));
			await page.evaluate(() => { window.fail = false; });
			await byName('恢复继承').click();
			await byName('应用策略').click();
			await page.waitForFunction(() => document.querySelector('.nd-more:not([hidden]) .nd-result').textContent.includes('已应用'));
			assert.equal(await choice.inputValue(), 'inherit');
			await byName('命名').click();
			await page.getByLabel('设备备注').fill('设备甲');
			await byName('保存名称').click();
			await byName('设备甲').waitFor();
			await byName('书房工作站').click();
			assert.match(await panel.innerText(), /2001:db8:0:1::17/);
			await page.locator('.nd-open').evaluate(el => el.scrollIntoView({block:'start'}));
			await shot('static');
			await page.getByLabel('搜索设备').fill('192.0.2.17');
			assert.equal(await page.locator('.nd-name').count(), 2);
			await page.getByLabel('筛选设备').selectOption('online');
			assert.equal(await page.locator('.nd-name').count(), 1);
			await load({readonly:true});
			await byName('随身手机').click();
			assert.equal(await byName('应用策略').count(),0);
			assert.equal(await byName('命名').count(),0);
			await load({noPlugin:true});
			assert.match(await page.locator('.nx-devices').innerText(),/未安装 PassWall/);
			await page.evaluate(() => {
				window.snapshot.devices[0].alias = '<img src=x onerror=alert(1)>';
				Object.defineProperty(document,'hidden',{value:true,configurable:true});
				return window.tick();
			});
			assert.equal(await page.evaluate(() => window.calls.length),1);
			await page.evaluate(() => { delete document.hidden; return window.tick(); });
			assert.equal(await page.locator('img').count(),0);
			assert.match(await page.locator('.nx-devices').innerText(), /<img src=x/);
			await load({wizard:true});
			const w = page.locator('#nx-wifi_width');
			assert.equal(await w.inputValue(), 'keep');
			await w.selectOption('auto');
			await shot('width');
			await byName('仅应用带宽').click();
			assert.match(await page.locator('#view').innerText(), /信道繁忙/);
			await load({wizard:true,dark:true});
			await w.selectOption('80');
			await w.scrollIntoViewIfNeeded();
			await shot('manual');
			const wizard = (await metrics()).select;
			for (const dimensions of wizard) assert.deepEqual(dimensions, light.select[0]);
			console.log('Wizard controls',size,JSON.stringify(wizard));
			await byName('仅应用带宽').click();
			assert.match(await page.locator('#view').innerText(), /手动上限/);
			await page.locator('#nx-wifi_profile').selectOption('split');
			await w.selectOption('160');
			assert.equal(await byName('仅应用带宽').count(), 0);
			await page.locator('#nx-wan_mode').selectOption('wisp');
			assert(await page.locator('#nx-wifi_profile option[value="mlo"]').isDisabled());
			assert.deepEqual(errors,[]);
			console.log('PASS',size,'dual stack, MLO, policy, failure, inheritance, alias, search, ACL, no plugin, hidden, text safety, width, WISP');
			await page.close();
		}
	} finally { await browser.close(); }
})().catch(err => { console.error(err.message); process.exitCode = 1; });
