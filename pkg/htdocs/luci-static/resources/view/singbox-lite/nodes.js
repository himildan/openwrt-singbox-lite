'use strict';
'require form';
'require rpc';
'require uci';
'require view';
'require ui';

var callNodes = rpc.declare({ object: 'singbox-lite', method: 'nodes', expect: { '': {} } });
var callTest = rpc.declare({ object: 'singbox-lite', method: 'test', params: [ 'tag' ], expect: { '': {} } });
var callUpdateSub = rpc.declare({ object: 'singbox-lite', method: 'update_sub', expect: { '': {} } });
var callManual = rpc.declare({ object: 'singbox-lite', method: 'manual_nodes', expect: { '': {} } });
var callDeleteNode = rpc.declare({ object: 'singbox-lite', method: 'delete_node', params: [ 'tag' ], expect: { '': {} } });
var callSetOrder = rpc.declare({ object: 'singbox-lite', method: 'set_order', params: [ 'order' ], expect: { '': {} } });
var callListSubs = rpc.declare({ object: 'singbox-lite', method: 'list_subs', expect: { '': {} } });
var callSaveSub = rpc.declare({ object: 'singbox-lite', method: 'save_sub', params: [ 'section', 'name', 'url', 'whitelist' ], expect: { '': {} } });
var callDeleteSub = rpc.declare({ object: 'singbox-lite', method: 'delete_sub', params: [ 'section' ], expect: { '': {} } });
var callAddManual = rpc.declare({ object: 'singbox-lite', method: 'add_manual', params: [ 'link' ], expect: { '': {} } });
var callDeleteManual = rpc.declare({ object: 'singbox-lite', method: 'delete_manual', params: [ 'section', 'index' ], expect: { '': {} } });
var callClearNodes = rpc.declare({ object: 'singbox-lite', method: 'clear_nodes', expect: { '': {} } });

// Button-side operation status: 获取中... while saving, then a colored
// result that survives the post-save reload via sessionStorage.
function opStatus(key) {
	var el = E('span', { style: 'margin-left:0.8em' }, '');
	try {
		var v = sessionStorage.getItem(key);
		if (v) {
			sessionStorage.removeItem(key);
			el.textContent = v === 'ok' ? _('已保存并应用') : _('失败');
			el.style.color = v === 'ok' ? 'green' : 'red';
			setTimeout(function() { el.textContent = ''; }, 5000);
		}
	} catch (e) {}
	el.mark = function(state) {
		if (state === 'busy') { el.textContent = _('获取中...'); el.style.color = ''; }
		else {
			try { sessionStorage.setItem(key, state); } catch (e) {}
		}
	};
	return el;
}

// ping result colour: <500 green, 500-1000 orange, >1000 red, timeout grey
function showPing(cell, delay) {
	if (!cell) return;
	if (delay >= 0) {
		cell.textContent = delay + ' ms';
		cell.style.color = delay < 500 ? 'green' : (delay <= 1000 ? 'orange' : 'red');
		cell.style.fontWeight = 'bold';
	} else {
		cell.textContent = _('超时');
		cell.style.color = '#888';
		cell.style.fontWeight = '';
	}
}

// LuCI modal confirm instead of the browser native dialog
function confirmModal(text, onOk) {
	ui.showModal(_('确认'), [
		E('p', {}, text),
		E('div', { class: 'right' }, [
			E('button', { class: 'btn', click: function(ev) {
				ev.preventDefault(); ui.hideModal();
			} }, _('取消')), ' ',
			E('button', { class: 'btn cbi-button cbi-button-remove', click: function(ev) {
				ev.preventDefault(); ui.hideModal(); onOk();
			} }, _('确定'))
		])
	]);
}

// Apply a backend change immediately (no LuCI form save involved),
// refresh nodes, stay on the subs tab.
function applyAndReload() {
	setActiveTab('subs');
	return L.resolveDefault(callUpdateSub(), {}).then(function() {
		location.reload();
	});
}

// Remember the active sub-tab across LuCI form re-renders (save/add
// re-renders the whole map, which used to jump back to 节点 and leak
// the 订阅 sections underneath it).
function activeTab() {
	if (location.hash === '#subs') return 'subs';
	try { return sessionStorage.getItem('sbl-nodes-tab') || 'nodes'; }
	catch (e) { return 'nodes'; }
}
function setActiveTab(name) {
	try { sessionStorage.setItem('sbl-nodes-tab', name); } catch (e) {}
	history.replaceState(null, '', '#' + name);
	applyTab();
}
// CSS controls pane visibility from a body attribute, so sections
// re-rendered by LuCI after add/save land in the right pane by
// themselves (JS inline styles were bypassed by that re-render).
function applyTab() {
	document.body.setAttribute('data-sbl-tab', activeTab());
	if (!document.getElementById('sbl-pane-css')) {
		var style = E('style', { id: 'sbl-pane-css' },
			'.sbl-pane{display:none!important}' +
			'body[data-sbl-tab="nodes"] .sbl-pane[data-sbl-pane="nodes"],' +
			'body[data-sbl-tab="subs"] .sbl-pane[data-sbl-pane="subs"]{display:block!important}');
		document.head.appendChild(style);
	}
}

function trunc(s, n) {
	s = String(s || '');
	return s.length > n ? s.substring(0, n - 1) + '…' : s;
}

function pane(section, name) {
	var orig = section.render.bind(section);
	section.render = function() {
		return Promise.resolve(orig()).then(function(node) {
			node.classList.add('sbl-pane');
			node.setAttribute('data-sbl-pane', name);
			return node;
		});
	};
	return section;
}

function tabBar(tabs) {
	var bar = E('ul', { class: 'cbi-tabmenu' });
	tabs.forEach(function(t, i) {
		var a = E('a', {
			href: '#',
			click: function(ev) {
				ev.preventDefault();
				bar.querySelectorAll('li').forEach(function(li) { li.classList.remove('cbi-tab'); li.classList.add('cbi-tab-disabled'); });
				a.parentNode.classList.remove('cbi-tab-disabled');
				a.parentNode.classList.add('cbi-tab');
				setActiveTab(t[0]);
			}
		}, t[1]);
		bar.appendChild(E('li', { class: t[0] === activeTab() ? 'cbi-tab' : 'cbi-tab-disabled' }, [ a ]));
	});
	return E('div', { class: 'cbi-section' }, [ bar ]);
}

return view.extend({
	load: function() {
		return Promise.all([ uci.load('singbox-lite'), L.resolveDefault(callNodes(), { nodes: [] }), L.resolveDefault(callManual(), { manual: [] }), L.resolveDefault(callListSubs(), { subs: [] }) ]);
	},
	render: function(data) {
		var nodes = data[1].nodes || [];
		var manual = data[2].manual || [];
		var subs = data[3].subs || [];
		var m, s, o;

		m = new form.Map('singbox-lite', null, null);

		s = m.section(form.TypedSection);
		s.anonymous = true; s.addremove = false;
		s.render = function() {
			return tabBar([ [ 'nodes', _('节点') ], [ 'subs', _('订阅') ] ]);
		};


		// leading flag emoji in its own color span
		var nameCell = function(name) {
			var m = String(name).match(/^([\u{1F1E6}-\u{1F1FF}]{2}|[A-Z]{2})\s*(.*)$/u);
			if (!m) return trunc(name, 28);
			return E('span', {}, [ E('span', { style: 'color:#e67e22;font-weight:bold' }, m[1]), ' ', trunc(m[2], 24) ]);
		};
		// node list (custom table)
		s = m.section(form.TypedSection);
		s.anonymous = true; s.addremove = false;
		s.render = function() {
			var rows = nodes.map(function(n, idx) {
				var pingCell = E('td', { class: 'td', id: 'ping-' + idx }, '-');
				var btn = E('button', {
					class: 'btn cbi-button cbi-button-action',
					click: function(ev) {
						ev.preventDefault();
						pingCell.textContent = '…';
						L.resolveDefault(callTest(n.tag), {}).then(function(res) {
							showPing(pingCell, res.delay);
						});
					}
				}, _('检测'));
				var delBtn = E('button', {
					class: 'btn cbi-button cbi-button-remove',
					click: function(ev) {
						ev.preventDefault();
						confirmModal(_('删除节点「') + n.name + _('」？更新订阅后也不会恢复。'), function() {
							L.resolveDefault(callDeleteNode(n.tag), {}).then(function() {
								setActiveTab('nodes'); location.reload();
							});
						});
					}
				}, _('删除'));
				var saveOrder = function(tbody) {
					var order = Array.prototype.map.call(
						tbody.querySelectorAll('tr[data-tag]'),
						function(tr) { return tr.getAttribute('data-tag'); });
					L.resolveDefault(callSetOrder(JSON.stringify(order)), {});
				};
				var handle = E('span', {
					style: 'cursor:move;user-select:none;padding:0 0.3em',
					title: _('拖拽排序'),
					mousedown: function(ev) {
						ev.preventDefault();
						var tr = ev.currentTarget.closest('tr');
						var tbody = tr.parentNode;
						tr.style.opacity = '0.4';
						var onMove = function(e2) {
							var rows = tbody.querySelectorAll('tr[data-tag]');
							for (var i = 0; i < rows.length; i++) {
								var r = rows[i].getBoundingClientRect();
								if (e2.clientY < r.top + r.height / 2) {
									if (rows[i] !== tr)
										tbody.insertBefore(tr, rows[i]);
									break;
								}
								if (i === rows.length - 1)
									tbody.appendChild(tr);
							}
						};
						var onUp = function() {
							document.removeEventListener('mousemove', onMove);
							document.removeEventListener('mouseup', onUp);
							tr.style.opacity = '';
							saveOrder(tbody);
						};
						document.addEventListener('mousemove', onMove);
						document.addEventListener('mouseup', onUp);
					}
				}, '⠿');
				return E('tr', { class: 'tr', 'data-tag': n.tag				}, [
					E('td', { class: 'td', style: 'white-space:nowrap;overflow:hidden;max-width:220px', title: n.name }, [ handle, nameCell(n.name) ]),
					E('td', { class: 'td', style: 'white-space:nowrap' }, n.type),
					E('td', { class: 'td', style: 'white-space:nowrap;overflow:hidden;max-width:200px', title: n.server }, trunc(n.server, 26)),
					E('td', { class: 'td' }, String(n.port || '')),
					pingCell,
					E('td', { class: 'td', style: 'white-space:nowrap' }, [ btn, ' ', delBtn ])
				]);
			});
			var testAll = E('button', {
				class: 'btn cbi-button cbi-button-apply',
				click: function(ev) {
					ev.preventDefault();
					ev.target.disabled = true;
					ev.target.textContent = _('测试中…');
					// batch: max 30 per round, sequential rounds
					var queue = nodes.slice();
					var next = function() {
						var batch = queue.splice(0, 30);
						var batchStart = nodes.length - queue.length - batch.length;
						if (!batch.length) {
							ev.target.disabled = false;
							ev.target.textContent = _('测试订阅');
							return;
						}
						var chain = Promise.resolve();
						batch.forEach(function(n, j) {
							chain = chain.then(function() {
								var cell = document.getElementById('ping-' + (batchStart + j));
								if (cell) cell.textContent = '…';
								return L.resolveDefault(callTest(n.tag), {}).then(function(res) {
									showPing(cell, res.delay);
								});
							});
						});
						chain.then(next);
					};
					next();
				}
			}, _('测试订阅'));

			var clearAll = E('button', {
				class: 'btn cbi-button cbi-button-remove',
				click: function(ev) {
					ev.preventDefault();
					confirmModal(_('清除当前列表全部 ') + nodes.length + _(' 条节点？更新订阅后可恢复。'), function() {
						L.resolveDefault(callClearNodes(), {}).then(function() { location.reload(); });
					});
				}
			}, _('清除全部节点'));
			return E('div', { class: 'cbi-section' }, [
				E('p', { style: 'display:flex;align-items:center;gap:0.8em' },
					[ testAll, E('span', {}, _('共') + ' ' + nodes.length + ' ' + _('条')),
					  E('span', { style: 'flex:1' }), clearAll ]),
				E('table', { class: 'table' }, [
					E('tr', { class: 'tr table-titles' }, [
						E('th', { class: 'th' }, _('名称')),
						E('th', { class: 'th' }, _('协议')),
						E('th', { class: 'th' }, _('地址')),
						E('th', { class: 'th' }, _('端口')),
						E('th', { class: 'th' }, 'ping'),
						E('th', { class: 'th' }, _('检测'))
					])
				].concat(rows))
			]);
		};

		pane(s, 'nodes');

		// subscriptions: HomeProxy-style modal add/edit, but saving goes
		// through the backend immediately (no LuCI form save involved)
		s = m.section(form.TypedSection);
		s.anonymous = true; s.addremove = false;
		s.render = function() {
			var openSubModal = function(sub) {
				var nameIn = E('input', { class: 'cbi-input-text', style: 'width:100%', value: sub ? sub.name : '', placeholder: _('名称') });
				var urlIn = E('input', { class: 'cbi-input-text', type: 'text', autocomplete: 'off', style: 'width:100%', value: sub ? sub.url : '', placeholder: _('订阅地址') });
				var wlIn = E('input', { class: 'cbi-input-text', style: 'width:100%', value: sub ? sub.whitelist : '', placeholder: _('过滤节点（白名单正则，留空不启用）') });
				var err = E('p', { style: 'color:red;display:none' }, _('订阅地址不能为空'));
				var field = function(label, input) {
					return E('div', { class: 'cbi-value' }, [
						E('label', { class: 'cbi-value-title' }, label),
						E('div', { class: 'cbi-value-field' }, [ input ]) ]);
				};
				ui.showModal(sub ? _('编辑订阅') : _('添加订阅'), [
					field(_('名称'), nameIn),
					field(_('订阅地址'), urlIn),
					field(_('过滤节点（白名单）'), wlIn),
					err,
					E('div', { class: 'right' }, [
						E('button', { class: 'btn', click: function(ev) {
							ev.preventDefault(); ui.hideModal();
						} }, _('取消')), ' ',
						E('button', { class: 'btn cbi-button cbi-button-positive', click: function(ev) {
							ev.preventDefault();
							if (!urlIn.value.trim()) { err.style.display = ''; return; }
							ev.target.disabled = true;
							ev.target.textContent = _('保存中...');
							subStatus.mark('busy');
							L.resolveDefault(callSaveSub(sub ? sub.section : '',
								nameIn.value.trim(), urlIn.value.trim(),
								wlIn.value.trim()), {})
								.then(function(r) {
									subStatus.mark(r && r.ok === false ? 'fail' : 'ok');
									ui.hideModal(); return applyAndReload();
								});
						} }, _('保存'))
					])
				]);
				nameIn.focus();
			};
			var rows = subs.map(function(sub) {
				var editBtn = E('button', {
					class: 'btn cbi-button cbi-button-edit',
					click: function(ev) { ev.preventDefault(); openSubModal(sub); }
				}, _('编辑'));
				var delBtn = E('button', {
					class: 'btn cbi-button cbi-button-remove',
					click: function(ev) {
						ev.preventDefault();
						confirmModal(_('删除订阅「') + sub.name + _('」？'), function() {
							L.resolveDefault(callDeleteSub(sub.section), {}).then(applyAndReload);
						});
					}
				}, _('删除'));
				return E('tr', { class: 'tr' }, [
					E('td', { class: 'td' }, sub.name),
					E('td', { class: 'td' }, '••••••'),
					E('td', { class: 'td' }, sub.whitelist || '-'),
					E('td', { class: 'td', style: 'white-space:nowrap;text-align:right' }, [ editBtn, ' ', delBtn ])
				]);
			});
			var subStatus = opStatus('sbl-sub-status');
			var addBtn = E('button', {
				class: 'btn cbi-button cbi-button-add',
				click: function(ev) { ev.preventDefault(); openSubModal(null); }
			}, _('添加订阅'));
			return E('div', { class: 'cbi-section' }, [
				E('h3', {}, _('订阅')),
				E('table', { class: 'table' }, [
					E('tr', { class: 'tr table-titles' }, [
						E('th', { class: 'th' }, _('名称')),
						E('th', { class: 'th' }, _('订阅地址')),
						E('th', { class: 'th' }, _('过滤节点（白名单）')),
						E('th', { class: 'th' }, '')
					])
				].concat(rows.length ? rows : [ E('tr', { class: 'tr' }, [
					E('td', { class: 'td', colspan: 4 }, _('（暂无订阅）')) ]) ])),
				E('p', {}, [ addBtn, subStatus ])
			]);
		};
		pane(s, 'subs');

		// manual nodes: parsed table (name/protocol/address/port), the
		// raw link is never shown; add/delete applies + re-parses at once
		s = m.section(form.TypedSection);
		s.anonymous = true; s.addremove = false;
		s.render = function() {
			var reloadSubs = applyAndReload;
			var manualStatus = opStatus('sbl-manual-status');
			var rows = manual.map(function(n) {
				var del = E('button', {
					class: 'btn cbi-button cbi-button-remove',
					click: function(ev) {
						ev.preventDefault();
						confirmModal(_('删除手动节点「') + n.name + _('」？'), function() {
							L.resolveDefault(callDeleteManual(n.section, String(n.index || 0)), {})
								.then(reloadSubs);
						});
					}
				}, _('删除'));
				return E('tr', { class: 'tr' }, [
					E('td', { class: 'td', style: n.ok ? '' : 'color:red' }, n.name),
					E('td', { class: 'td' }, n.type),
					E('td', { class: 'td' }, n.server),
					E('td', { class: 'td' }, String(n.port || '')),
					E('td', { class: 'td', style: 'text-align:right' }, [ del ])
				]);
			});
			var addBtn = E('button', {
				class: 'btn cbi-button cbi-button-add',
				click: function(ev) {
					ev.preventDefault();
					var input = E('textarea', {
						class: 'cbi-input-textarea', rows: 4, style: 'width:100%',
						placeholder: _('粘贴分享链接，一行一条（vless/vmess/ss/trojan/hy2/tuic）')
					});
					var err = E('p', { style: 'color:red;display:none' }, _('链接不能为空'));
					ui.showModal(_('添加手动节点'), [
						input, err,
						E('div', { class: 'right' }, [
							E('button', { class: 'btn', click: function(e2) {
								e2.preventDefault(); ui.hideModal();
							} }, _('取消')), ' ',
							E('button', { class: 'btn cbi-button cbi-button-positive', click: function(e2) {
								e2.preventDefault();
								var link = input.value.trim();
								if (!link) { err.style.display = ''; return; }
								e2.target.disabled = true;
								e2.target.textContent = _('保存中...');
								manualStatus.mark('busy');
								// one call per line: newlines do not survive
								// the rpcd/jshn transport
								var chain = Promise.resolve();
								link.split(/\r?\n/).forEach(function(line) {
									line = line.trim();
									if (!line) return;
									chain = chain.then(function() {
										return L.resolveDefault(callAddManual(line), {});
									});
								});
								chain.then(function() {
								manualStatus.mark('ok');
								ui.hideModal(); return reloadSubs();
							});
							} }, _('保存'))
						])
					]);
					input.focus();
				}
			}, _('添加手动节点'));
			return E('div', { class: 'cbi-section' }, [
				E('h3', {}, _('手动节点')),
				E('table', { class: 'table' }, [
					E('tr', { class: 'tr table-titles' }, [
						E('th', { class: 'th' }, _('名称')),
						E('th', { class: 'th' }, _('协议')),
						E('th', { class: 'th' }, _('地址')),
						E('th', { class: 'th' }, _('端口')),
						E('th', { class: 'th' }, '')
					])
				].concat(rows.length ? rows : [ E('tr', { class: 'tr' }, [
					E('td', { class: 'td', colspan: 5 }, _('（暂无手动节点）')) ]) ])),
				E('p', {}, [ addBtn, manualStatus ])
			]);
		};
		pane(s, 'subs');

		s = pane(m.section(form.NamedSection, 'main', 'main'), 'subs');
		var legacyAuto = (uci.sections('singbox-lite', 'subscription') || [])
			.some(function(sec) { return sec.auto_update === '1'; });
		o = s.option(form.Flag, 'auto_update', _('自动更新'));
		o.default = legacyAuto ? '1' : '0'; o.rmempty = false;
		o.description = _('对全部订阅统一判定；开启后按设定天数间隔在每天 04:17 检查');
		o = s.option(form.Value, 'auto_update_days', _('自动更新间隔（天）'));
		o.datatype = 'uinteger';
		o.default = '1'; o.rmempty = false;
		o.depends('auto_update', '1');
		o.description = _('默认 1 天；手动更新订阅后重新计时');

		s = m.section(form.TypedSection);
		s.anonymous = true; s.addremove = false;
		s.render = function() {
			var statusEl = E('span', { style: 'margin-left:0.8em' }, '');
			var btn = E('button', {
				class: 'btn cbi-button cbi-button-apply',
				click: function(ev) {
					ev.preventDefault();
					btn.disabled = true;
					statusEl.textContent = _('更新中...');
					statusEl.style.color = '';
					// save form first, then update; stay on the subs pane
					// (no reload, so the tab does not jump back to nodes)
					var timeout = new Promise(function(resolve) {
						setTimeout(function() { resolve({ ok: false, timeout: true }); }, 180000);
					});
					Promise.race([
						L.resolveDefault(callUpdateSub(), {}),
						timeout
					]).then(function(res) {
						btn.disabled = false;
						statusEl.textContent = res.ok ? _('完成') : _('失败');
						statusEl.style.color = res.ok ? 'green' : 'red';
					}).catch(function() {
						btn.disabled = false;
						statusEl.textContent = _('失败');
						statusEl.style.color = 'red';
					});
				}
			}, _('更新订阅'));
			return E('div', { class: 'cbi-section' }, [
				E('p', {}, [ btn, statusEl ])
			]);
		};

		pane(s, 'subs');

		applyTab();
		return m.render();
	}
});
