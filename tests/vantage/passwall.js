'use strict';
'require view';

/* DOM fixture for Lua CBI node_list. Intentionally inert. */
return view.extend({
	render() {
		const button = (action, text) => E('input', { type:'button', 'class':'btn cbi-button cbi-button-'+action, value:text });
		const titles = ['', '节点', 'Ping', 'TCPing', 'URL 测试', '操作'];
		const nodes = [
			['Studio A', '23 ms', '32 ms', '124 ms'], ['Studio B', '47 ms', '58 ms', '158 ms'],
			['Studio C', '85 ms', '90 ms', '206 ms'], ['Lab', '—', '—', '—']
		];
		const check = () => E('input', { type:'checkbox', 'class':'cbi-input-checkbox', 'aria-label':'选择' });
		const rows = nodes.map(row => E('tr', { 'class':'tr cbi-section-table-row' }, [
			check(), ...row, [button('edit','编辑'),button('apply','使用'),button('remove','删除')]
		].map((cell,i) => E('td', { 'class':i === 5?'td cbi-section-table-cell nowrap cbi-section-actions pw-actions':'td cbi-value-field', 'data-title':titles[i] },
			i === 5 ? [E('div',{'class':'node-wrapper'},cell)]:[cell]))));
		return E('div',{'class':'cbi-map'},[
			E('h2',{},['PassWall']), E('div',{'class':'cbi-section cbi-tblsection'},[
				E('h3',{},['节点列表']),
				E('table',{'class':'table cbi-section-table'},[
					E('thead',{},[E('tr',{'class':'tr cbi-section-table-titles'},titles.map((t,i)=>E('th',{'class':'th cbi-section-table-cell'},[i?t:check()])))]),
					E('tbody',{},rows)
				]),
				E('div',{'class':'cbi-section-create cbi-tblsection-create'},[button('add','添加节点')])
			])
		]);
	},
	handleSave:null,handleSaveApply:null,handleReset:null
});
