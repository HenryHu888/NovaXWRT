// Optional offline runner for pure ucode tests. It has no host modules.
const { chromium } = require('playwright');
const { readFileSync } = require('node:fs');
const { createHash } = require('node:crypto');
const path = require('node:path');
const assert = require('node:assert/strict');

function asset(filename, digest) {
	const bytes = readFileSync(path.join(process.env.UCODE_WASM_DIR, filename));
	assert.equal(createHash('sha256').update(bytes).digest('hex'), digest);
	return bytes;
}

(async () => {
	const js = asset('ucode.js', 'a519f76cc9993240c0347ce9ddc0d3e122d8727993549694d348f3639d110ba1');
	const wasm = asset('ucode.wasm', '8553b512e8613a050d910a40229ce864ced355f1600bd0ff26cd214f9f9f0036');
	const src = readFileSync(process.argv[2], 'utf8');
	const browser = await chromium.launch({ executablePath:process.env.CHROME || undefined, headless:true,
		args:['--disable-background-networking'] });
	try {
		const page = await browser.newPage({offline:true});
		await page.route('**/*', route => route.abort());
		await page.addScriptTag({content:js.toString('utf8')});
		const [out, error] = await page.evaluate(async ({data, src}) => {
			const u = await ucodeWasm({wasmBinary:Uint8Array.from(atob(data), c => c.charCodeAt(0))});
			const len = u.lengthBytesUTF8(src), ptr = u._malloc(len + 1);
			u.stringToUTF8(src, ptr, len + 1);
			u._ucode_run(ptr);
			u._free(ptr);
			u.flushTty(false);
			return [u.UTF8ToString(u._ucode_get_output()), u.UTF8ToString(u._ucode_get_error()) + (u.stderrText || '')];
		}, {data:wasm.toString('base64'),src});
		process.stdout.write(out);
		if (error) {
			process.stderr.write(error);
			process.exitCode = 1;
		}
	} finally { await browser.close(); }
})().catch(err => { console.error(err.message); process.exitCode = 1; });
