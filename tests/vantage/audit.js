/* Playwright evaluation. Only return structural labels and computed styles.
 * Include generated boxes but skip offscreen/hidden accessibility labels. */
() => {
	const violations = new Set(), controls = {}, tracks = {}, toggles = [];
	const label = el => el.tagName.toLowerCase() + Array.from(el.classList).slice(0, 3).map(v => '.' + v).join('');
	const visible = el => el.getClientRects().length && el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true}) && el.clientWidth > 1;
	function examine(el, pseudo) {
		const cs = getComputedStyle(el, pseudo);
		if (pseudo && (cs.content === 'none' || cs.content === 'normal')) return;
		if (cs.opacity === '0' || cs.visibility === 'hidden' || cs.display === 'none') return;
		const errors = [];
		for (const side of ['Top','Right','Bottom','Left']) {
			if (parseFloat(cs['border'+side+'Width']) > 0 && !/transparent|,\s*0\)$/.test(cs['border'+side+'Color'])) {
				errors.push('border-' + side + '=' + cs['border'+side+'Width']);
				break;
			}
		}
		if (parseFloat(cs.outlineWidth) > 0 && cs.outlineStyle !== 'none') errors.push('outline');
		if (cs.boxShadow !== 'none' || cs.textShadow !== 'none' || /drop-shadow/.test(cs.filter)) errors.push('shadow');
		if (/gradient\(/.test(cs.backgroundImage + cs.maskImage)) errors.push('gradient');
		if (errors.length) violations.add(label(el) + (pseudo || '') + ' ' + errors.join(','));
	}
	for (const el of document.body.querySelectorAll('*')) {
		if (!visible(el)) continue;
		for (const ps of [null, '::before', '::after']) examine(el, ps);
		if (el.matches('.nx-app :is(.nx-toggle, .nx-dns .cbi-value) input[type=checkbox]')) {
			const row = el.closest('.cbi-value'), title = row.querySelector(':scope > label');
			const box = el.getBoundingClientRect(), bounds = row.getBoundingClientRect();
			// A grid cell can be much wider than its text, especially with display: contents.
			const range = document.createRange();
			range.selectNodeContents(title);
			const text = Array.from(range.getClientRects());
			if (!text.length || text.some(r => r.left < box.right && box.left < r.right && r.top < box.bottom && box.top < r.bottom))
				violations.add('switch overlaps label: ' + title.textContent);
			if ([box, ...text].some(r => r.left < Math.max(0, bounds.left) - .5 || r.right > Math.min(innerWidth, bounds.right) + .5 ||
				r.top < bounds.top - .5 || r.bottom > bounds.bottom + .5))
				violations.add('switch or label outside row: ' + title.textContent);
			toggles.push({ label: title.textContent, box: box.toJSON(), text: text.map(r => r.toJSON()) });
		}
		if (el.matches('button.btn, button.vt-btn, button.vt-icon-btn, input:not([type=hidden]), select, .cbi-button, a.vt-tab, .cbi-tabmenu a, .nx-heading a')) {
			const c = getComputedStyle(el);
			const key = label(el) + (el.type ? ':'+el.type : '');
			(controls[key] ??= new Set()).add([c.height,c.fontSize,c.fontWeight,c.lineHeight,c.paddingInlineStart,c.borderTopLeftRadius].join(' '));
		}
	}
	for (const [k,v] of Object.entries(controls)) tracks[k] = Array.from(v);
	const states = {};
	for (const [name, selector] of Object.entries({
		focus: ':focus-visible', error: '[aria-invalid=true], .cbi-input-invalid',
		selected: '[aria-current], [aria-selected=true]', disabled: ':disabled',
		switch: '.cbi-checkbox input[type=checkbox]', primary: '.cbi-button-apply, .nx-primary',
		surface: '.nx-section, .cbi-section, .vt-login-card, .vt-tile, .modal'
	})) {
		const el = Array.from(document.querySelectorAll(selector)).find(visible);
		if (!el) continue;
		const c = getComputedStyle(el);
		states[name] = {node:label(el), text:c.color, fill:c.backgroundColor, opacity:c.opacity,
			radius:c.borderRadius, size:c.fontSize, leading:c.lineHeight, weight:c.fontWeight};
	}
	const r = getComputedStyle(document.documentElement);
	return {
		width: document.documentElement.scrollWidth,
		mode: document.documentElement.dataset.darkmode,
		tokens: ['--v-ctl-h','--v-fs-md','--v-r','--v-icon'].map(k => r.getPropertyValue(k).trim()),
		violations: [...violations], controls: tracks, states, toggles,
		gradients: document.querySelectorAll('svg linearGradient,svg radialGradient').length
	};
}
