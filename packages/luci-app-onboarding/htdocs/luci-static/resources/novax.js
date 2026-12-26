'use strict';
'require baseclass';

const zh = /^zh/i.test(document.documentElement.lang || navigator.language);
function t(cn, en) { return zh ? cn : en; }

// Only views importing this helper request the shared stylesheet. Wait for
// it before LuCI swaps out the loader, but leave the controls usable on error.
function loadStyle(resource) {
	const url = L.resource(resource);
	const existing = Array.from(document.styleSheets).some(sheet => sheet.href?.split('?')[0] === new URL(url, location.href).href);
	if (existing) return Promise.resolve();
	return new Promise(resolve => {
		const stylesheet = E('link', { rel: 'stylesheet', href: url + '?v=' + encodeURIComponent(L.env?.resource_version || '1') });
		stylesheet.onload = stylesheet.onerror = () => resolve();
		document.head.append(stylesheet);
	});
}
const ready = loadStyle('novax.css');

function page(name, children) {
	const root = E('div', { 'class': 'nx nx-app nx-' + name }, children);
	return ready.then(() => root);
}

// Local filled shapes. Icons supplement real text, never convey status alone.
const paths = {
	network: 'M2 3h20v7H2zM10 12h4v3h8v6h-8v-3h-4v3H2v-6h8z',
	wifi: 'M1 8a16 16 0 0 1 22 0l-2.6 2.8a12 12 0 0 0-16.8 0zm4 4.4a10 10 0 0 1 14 0l-2.6 2.9a6 6 0 0 0-8.8 0zm4.2 4.7a4 4 0 0 1 5.6 0L12 21z',
	shield: 'M12 1 3 5v6c0 6 5 10 9 12 4-2 9-6 9-12V5zm0 4 5 2v4c0 3-2 6-5 8z',
	fan: 'M11 9C7 8 7 3 12 2c5-1 7 4 3 8 4-2 9 1 7 6s-7 4-9-1c0 5-5 8-9 4s0-9 6-7z',
	check: 'M2 13l3-3 5 5L20 4l3 3-13 13z',
	expand: 'M8 4l8 8-8 8-2-2 6-6-6-6z',
	down: 'M10 2h4v13h-4zm0 16h4v4h-4z',
	brand: 'M1 21V7a4 4 0 0 1 7-2.6l9 10V3h6v14a4 4 0 0 1-7 2.6l-9-10V21z'
};
function icon(name) {
	const ns = 'http://www.w3.org/2000/svg';
	const svg = document.createElementNS(ns, 'svg');
	svg.setAttribute('viewBox', '0 0 24 24');
	svg.setAttribute('aria-hidden', 'true');
	svg.setAttribute('class', 'nx-icon');
	const path = document.createElementNS(ns, 'path');
	path.setAttribute('d', paths[name]);
	path.setAttribute('fill', 'currentColor');
	svg.append(path);
	return svg;
}

function button(text, fn, primary) {
	return E('button', { type: 'button', 'class': 'btn' + (primary ? ' cbi-button-positive nx-primary' : ''), click: fn }, [ text ]);
}

function link(text, path, symbol) {
	return E('a', { href: L.url(path) }, symbol ? [icon(symbol), text] : [text]);
}

function title(text, actions) {
	return E('div', { 'class': 'nx-title' }, [
		E('h2', {}, [ icon('brand'), text ]), E('div', { 'class': 'nx-actions' }, actions || [])
	]);
}

function line(label, field, note) {
	const toggle = field.type === 'checkbox';
	if (note) field.setAttribute('aria-describedby', field.id + '-note');
	return E('div', { 'class': 'nx-row' + (toggle ? ' nx-toggle cbi-value' : '') }, [
		E('label', { 'for': field.id }, [ label ]),
		E('div', { 'class': toggle ? 'cbi-value-field' : 'nx-field' }, [
			toggle ? E('span', { 'class': 'cbi-checkbox' }, [field]) : field,
			note ? E('small', { id: field.id + '-note' }, [note]) : ''
		])
	]);
}

function input(id, value, type, placeholder) {
	const el = E('input', { id: 'nx-' + id, type: type || 'text',
		autocomplete: type === 'password' ? 'new-password' : 'off', placeholder: placeholder || '' });
	if (type === 'checkbox') el.checked = !!value;
	else el.value = value == null ? '' : value;
	return el;
}

function select(id, entries, value) {
	const el = E('select', { id: 'nx-' + id }, entries.map(([v, name]) => E('option', { value: v }, [ name ])));
	if (entries.some(([v]) => v === value)) el.value = value;
	return el;
}

function facts(rows) {
	return E('dl', { 'class': 'nx-facts' }, rows.flatMap(([label, value]) => [
		E('dt', {}, [ label ]), E('dd', {}, [ value == null ? '—' : value ])
	]));
}

function report(el, message, error) {
	el.hidden = !message;
	el.textContent = message || '';
	el.classList.toggle('nx-error', !!error);
}

function section(name, children, actions, kind) {
	return E('section', { 'class': 'nx-section' + (kind ? ' nx-' + kind : '') }, [
		E('div', { 'class': 'nx-heading' }, [ E('h3', {}, [ name ]), ...(actions || []) ]),
		...children
	]);
}

return baseclass.extend({ t, ready, loadStyle, page, icon, button, link, title, line, input, select, facts, report, section });
