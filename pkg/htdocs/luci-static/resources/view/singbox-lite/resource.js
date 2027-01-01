'use strict';
'require form';
'require rpc';
'require uci';
'require view';
'require ui';

var callStatus = rpc.declare({ object: 'singbox-lite', method: 'status', expect: { '': {} } });
var callUpdateCore = rpc.declare({ object: 'singbox-lite', method: 'update_core', expect: { '': {} } });
var callUpdateGeo = rpc.declare({ object: 'singbox-lite', method: 'update_geo', expect: { '': {} } });
var callTask = rpc.declare({ object: 'singbox-lite', method: 'task', params: [ 'name' ], expect: { '': {} } });
var callLog = rpc.declare({ object: 'singbox-lite', method: 'log', expect: { '': {} } });
var callClearLog = rpc.declare({ object: 'singbox-lite', method: 'clear_log', expect: { '': {} } });
var callSetLogDisabled = rpc.declare({ object: 'singbox-lite', method: 'set_log_disabled', params: [ 'disabled' ], expect: { '': {} } });
var callBackupData = rpc.declare({ object: 'singbox-lite', method: 'backup_data', expect: { '': {} } });
var callRestoreData = rpc.declare({ object: 'singbox-lite', method: 'restore_data', params: [ 'data' ], expect: { '': {} } });

// sing-box core log timestamps are hardcoded UTC (+0000); convert to
// the browser's local time for display.
function localizeLog(text) {
	return (text || '').replace(/^\+0000 (\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})/gm,
		function(m, y, mo, d, h, mi, sec) {
			var dt = new Date(Date.UTC(+y, +mo - 1, +d, +h, +mi, +sec));
			var p2 = function(n) { return (n < 10 ? '0' : '') + n; };
			return dt.getFullYear() + '-' + p2(dt.getMonth() + 1) + '-' + p2(dt.getDate()) +
				' ' + p2(dt.getHours()) + ':' + p2(dt.getMinutes()) + ':' + p2(dt.getSeconds());
		});
}

// Update button + status text on its right. The backend runs the update
// asynchronously and records the result in a task state file; poll it
// every 3s until done/latest/failed or the timeout (then 超时失败).
function updateButton(label, taskName, fn, map, timeoutMs) {
	var statusEl = E('span', {}, '');
	var btn = E('button', {
		class: 'btn cbi-button cbi-button-apply',
		click: function(ev) {
			ev.preventDefault();
			btn.disabled = true;
			statusEl.textContent = _('更新中...');
			statusEl.style.color = '';
			var started = Date.now();
			var finish = function(text, color) {
				btn.disabled = false;
				statusEl.textContent = text;
				statusEl.style.color = color;
				// refresh version displays + log without a page reload
				L.resolveDefault(callStatus(), {}).then(function(st) {
					document.querySelectorAll('.cbi-value').forEach(function(row) {
						var t = row.querySelector('.cbi-value-title');
						var f = row.querySelector('.cbi-value-field');
						if (!t || !f) return;
						if (t.textContent.trim() === _('sing-box 版本'))
							f.textContent = st.core_version || _('未安装');
						else if (t.textContent.trim() === _('geoip/geosite 版本'))
							f.textContent = st.geo_version || _('未下载');
						else if (t.textContent.trim() === _('设备架构'))
							f.textContent = st.core_arch || _('更新内核时自动识别');
					});
				});
				var pre = document.getElementById('sbl-log');
				if (pre)
					L.resolveDefault(callLog(), { log: '' }).then(function(r) {
						pre.textContent = r.disabled ? _('（日志已禁用）') :
							(localizeLog(r.log) || _('（暂无日志）'));
						pre.scrollTop = pre.scrollHeight;
					});
			};
			var pollTask = function() {
				if (Date.now() - started > timeoutMs) {
					finish(_('超时失败'), 'red');
					return;
				}
				L.resolveDefault(callTask(taskName), {}).then(function(res) {
					// ignore a stale state file from an earlier click
					if (res.time && res.time * 1000 < started - 5000)
						setTimeout(pollTask, 2000);
					else if (res.state === 'done')
						finish(_('完成'), 'green');
					else if (res.state === 'latest')
						finish(_('已是最新版本'), 'green');
					else if (res.state === 'failed')
						finish(_('超时失败'), 'red');
					else
						setTimeout(pollTask, 3000);
				}).catch(function() {
					setTimeout(pollTask, 3000);
				});
			};
			// Save directory/proxy changes via uci directly: map.save()
			// re-renders the form and would wipe this status text. Only
			// save when something actually changed (uci save/apply with
			// no changes rejects), and never let a save error block or
			// masquerade as the update result.
			var changed = false;
			[ 'core_dir', 'geo_dir', 'update_proxy' ].forEach(function(f) {
				var input = document.querySelector('input[name="cbid.singbox-lite.resource.' + f + '"]');
				if (input && input.value !== (uci.get('singbox-lite', 'resource', f) || '')) {
					uci.set('singbox-lite', 'resource', f, input.value);
					changed = true;
				}
			});
			var saveStep = changed ?
				uci.save().then(function() { return uci.apply(); }).catch(function() {
					ui.addNotification(null, E('p', _('目录/代理设置保存失败，仍继续检测更新')));
				}) : Promise.resolve();
			saveStep.then(function() {
				return L.resolveDefault(fn(), {});
			}).then(function(res) {
				if (res.started || res.ok)
					setTimeout(pollTask, 1000);
				else
					finish(_('启动失败'), 'red');
			}).catch(function() {
				finish(_('启动失败'), 'red');
			});
		}
	}, label);
	return E('span', { style: 'display:inline-flex;align-items:center;gap:0.6em' }, [ btn, statusEl ]);
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('singbox-lite'),
			L.resolveDefault(callStatus(), {}),
			L.resolveDefault(callLog(), { log: '' })
		]);
	},
	render: function(data) {
		var status = data[1], logText = data[2].log || '';
		var logDisabled = (uci.get('singbox-lite', 'main', 'log_disabled') === '1') ||
			data[2].disabled === true;
		var m, s, o;

		m = new form.Map('singbox-lite', null, null);

		s = m.section(form.NamedSection, 'resource', 'resource');

		o = s.option(form.DummyValue, '_core_version', _('sing-box 版本'));
		o.cfgvalue = function() { return status.core_version || _('未安装'); };

		o = s.option(form.DummyValue, '_core_arch', _('设备架构'));
		o.cfgvalue = function() { return status.core_arch || _('更新内核时自动识别'); };

		o = s.option(form.Value, 'core_dir', _('内核文件目录'));
		o.default = '/etc/singbox-lite'; o.rmempty = false;

		o = s.option(form.DummyValue, '_geo_version', _('geoip/geosite 版本'));
		o.cfgvalue = function() { return status.geo_version || _('未下载'); };

		o = s.option(form.Value, 'geo_dir', _('geo 文件目录'));
		o.default = '/etc/singbox-lite/geo'; o.rmempty = false;


		o = s.option(form.ListValue, 'update_proxy_mode', _('代理更新地址'));
		o.value('', _('直连'));
		o.value('ghproxy', 'ghproxy.net');
		o.value('ghproxy2', 'gh-proxy.com');
		o.value('custom', _('自定义'));
		o.default = '';
		o.description = _('下载内核/geo 时使用的镜像前缀，第三方服务失效时换另一个或自定义');
		o = s.option(form.Value, 'update_proxy', _('自定义代理地址'));
		o.depends('update_proxy_mode', 'custom');
		o.placeholder = 'https://ghproxy.example.com/';

		s = m.section(form.TypedSection);
		s.anonymous = true; s.addremove = false;
		s.render = function() {
			var logCheckbox = E('input', {
				type: 'checkbox',
				checked: logDisabled ? 'checked' : null,
				change: function(ev) {
					var dis = ev.target.checked;
					var pre = document.getElementById('sbl-log');
					ev.target.disabled = true;
					L.resolveDefault(callSetLogDisabled(dis ? '1' : '0'), {}).then(function(res) {
						ev.target.disabled = false;
						if (!res.ok) {
							ev.target.checked = !dis;
							ui.addNotification(null, E('p', _('日志设置失败')));
							return;
						}
						if (pre)
							pre.textContent = dis ? _('（日志已禁用）') : _('（暂无日志）');
						if (!dis) {
							L.resolveDefault(callLog(), { log: '' }).then(function(r) {
								if (pre) pre.textContent = localizeLog(r.log) || _('（暂无日志）');
							});
						}
					});
				}
			});
			// Mimic a form row (empty title + value field) so the buttons'
			// left edge aligns with the 代理更新地址 input above.
			return E('div', { class: 'cbi-section' }, [
				E('div', { class: 'cbi-value' }, [
					E('label', { class: 'cbi-value-title' }, ''),
					E('div', { class: 'cbi-value-field', style: 'display:flex;flex-direction:column;gap:0.8em;align-items:flex-start' }, [
						updateButton(_('更新 sing-box 内核'), 'core', callUpdateCore, m, 180000),
						updateButton(_('更新 geoip/geosite'), 'geo', callUpdateGeo, m, 120000)
					])
				]),
				E('hr', { style: 'border:none;border-top:1px solid #ccc;margin:1em 0' }),
				E('div', { class: 'cbi-value' }, [
					E('label', { class: 'cbi-value-title' }, ''),
					E('div', { class: 'cbi-value-field' }, [
						E('span', { style: 'display:inline-flex;align-items:center;gap:0.8em;flex-wrap:wrap' }, [
							E('button', {
								class: 'btn cbi-button cbi-button-apply',
								click: function(ev) {
									ev.preventDefault();
									var btn = ev.target; btn.disabled = true;
									L.resolveDefault(callBackupData(), {}).then(function(res) {
										btn.disabled = false;
										if (!res.data) {
											ui.addNotification(null, E('p', _('备份失败')));
											return;
										}
										var bin = atob(res.data);
										var bytes = new Uint8Array(bin.length);
										for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
										var blob = new Blob([ bytes ], { type: 'application/json' });
										var d = new Date(), pad = function(n) { return ('0' + n).slice(-2); };
										var name = 'singbox-lite_backup_' + d.getFullYear() + pad(d.getMonth() + 1) + pad(d.getDate()) +
											'-' + pad(d.getHours()) + pad(d.getMinutes()) + '.json';
										var a = E('a', { href: URL.createObjectURL(blob), download: name });
										document.body.appendChild(a); a.click(); a.remove();
										ui.addNotification(null, E('p', _('备份已下载：') + name));
									});
								}
							}, _('备份数据')),
							E('button', {
								class: 'btn cbi-button',
								style: 'background:#e67e22;color:#fff;border-color:#d35400',
								click: function(ev) {
									ev.preventDefault();
									var input = E('input', { type: 'file', accept: '.json,application/json', style: 'display:none' });
									input.addEventListener('change', function() {
										var file = input.files && input.files[0];
										if (!file) return;
										var reader = new FileReader();
										reader.onload = function() {
											var text = String(reader.result || '');
											var parsed = null;
											try { parsed = JSON.parse(text); } catch (e) {}
											if (!parsed || parsed.app !== 'singbox-lite') {
												ui.addNotification(null, E('p', _('不是有效的 SingBox-Lite 备份文件')));
												return;
											}
											ui.showModal(_('恢复数据'), [
												E('p', _('将用备份（') + (parsed.time || _('未知时间')) + _('）覆盖当前全部设置和节点，并重启服务。当前数据会另存一份在路由器上以便回滚。确定恢复？')),
												E('div', { class: 'right' }, [
													E('button', { class: 'btn', click: function() { ui.hideModal(); } }, _('取消')),
													' ',
													E('button', {
														class: 'btn cbi-button cbi-button-apply',
														click: function() {
															ui.hideModal();
															var b64 = btoa(unescape(encodeURIComponent(text)));
															L.resolveDefault(callRestoreData(b64), {}).then(function(res) {
																if (res.ok) {
																	ui.addNotification(null, E('p', _('恢复成功，正在刷新页面...')));
																	setTimeout(function() { location.reload(); }, 1500);
																} else {
																	ui.addNotification(null, E('p', _('恢复失败，当前数据未被覆盖')));
																}
															});
														}
													}, _('确定恢复'))
												])
											]);
										};
										reader.readAsText(file);
									});
									document.body.appendChild(input); input.click(); input.remove();
								}
							}, _('恢复数据'))
						]),
						E('div', { style: 'color:#c00;margin-top:0.5em' },
							_('备份文件含订阅相关敏感信息，请妥善保管。'))
					])
				]),
				E('div', { style: 'display:flex;justify-content:space-between;align-items:center' }, [
					E('span', { style: 'display:inline-flex;align-items:center;gap:0.4em' }, [
						logCheckbox,
						E('label', {}, _('禁用')),
						E('h3', { style: 'margin:0' }, _('日志'))
					]),
					E('button', {
						class: 'btn cbi-button cbi-button-remove',
						click: function(ev) {
							ev.preventDefault();
							var pre = document.getElementById('sbl-log');
							if (pre) pre.textContent = _('（暂无日志）');
							L.resolveDefault(callClearLog(), {}).then(function(res) {
								if (!res.ok)
									ui.addNotification(null, E('p', _('日志清除失败')));
							});
						}
					}, _('内容清除'))
				]),
				E('pre', {
					id: 'sbl-log',
					style: 'max-height:400px;overflow:auto;white-space:pre-wrap;font-size:12px'
				}, logDisabled ? _('（日志已禁用）') : (localizeLog(logText) || _('（暂无日志）')))
			]);
		};

		return m.render();
	}
});
