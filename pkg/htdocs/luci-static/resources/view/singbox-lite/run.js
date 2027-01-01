'use strict';
'require form';
'require rpc';
'require uci';
'require view';
'require poll';

var callStatus = rpc.declare({ object: 'singbox-lite', method: 'status', expect: { '': {} } });
var callNodes = rpc.declare({ object: 'singbox-lite', method: 'nodes', expect: { '': {} } });

// Tag a form section's DOM node as a tab pane (GridSection cannot live
// inside a NamedSection tab, so panes are shown/hidden by a custom tab bar).
function activeTab() {
	if (location.hash === '#rule' || location.hash === '#dns')
		return location.hash.substring(1);
	try { return sessionStorage.getItem('sbl-run-tab') || 'route'; }
	catch (e) { return 'route'; }
}
function applyTab() {
	document.body.setAttribute('data-sbl-run-tab', activeTab());
	if (!document.getElementById('sbl-run-pane-css')) {
		var style = E('style', { id: 'sbl-run-pane-css' },
			'.sbl-pane{display:none!important}' +
			'body[data-sbl-run-tab="route"] .sbl-pane[data-sbl-pane="route"],' +
			'body[data-sbl-run-tab="rule"] .sbl-pane[data-sbl-pane="rule"],' +
			'body[data-sbl-run-tab="dns"] .sbl-pane[data-sbl-pane="dns"]{display:block!important}' +
			// "自定义" option is gray in the open dropdown list only;
			// the closed select keeps the normal text color.
			'select option[value="custom"]{color:#999}' +
			// Rule/DNS lists: manual drag order only, no header-click sort.
			'.sbl-pane[data-sbl-pane="rule"] th,.sbl-pane[data-sbl-pane="dns"] th{pointer-events:none}');
		document.head.appendChild(style);
	}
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
				try { sessionStorage.setItem('sbl-run-tab', t[0]); } catch (e) {}
				history.replaceState(null, '', '#' + t[0]);
				applyTab();
			}
		}, t[1]);
		bar.appendChild(E('li', { class: t[0] === activeTab() ? 'cbi-tab' : 'cbi-tab-disabled' }, [ a ]));
	});
	return E('div', { class: 'cbi-section' }, [ bar ]);
}

return view.extend({
	load: function() {
		return Promise.all([ uci.load('singbox-lite'), L.resolveDefault(callNodes(), { nodes: [] }) ]);
	},
	render: function(data) {
		var nodes = data[1].nodes || [];
		var m, s, o;

		m = new form.Map('singbox-lite', null, null);

		// status bar (10s poll, paused while page hidden, DOM touched on change)
		s = m.section(form.TypedSection);
		s.anonymous = true; s.addremove = false;
		s.render = function() {
			var lastText = '';
			poll.add(function() {
				if (document.hidden)
					return Promise.resolve();
				return L.resolveDefault(callStatus(), {}).then(function(res) {
					var el = document.getElementById('sbl_status');
					if (!el) return;
					var text = res.running
						? '● 运行中' +
						  (res.current_node ? '　当前节点：' + res.current_node : '') +
						  (res.core_version ? '　内核 ' + res.core_version : '') +
						  (res.transparent ? '' : '　⚠ 透明代理未生效（查看日志）')
						: '● 未运行';
					if (text !== lastText) {
						lastText = text;
						el.textContent = text;
						el.style.color = res.running ? 'green' : 'red';
					}
				});
			}, 10);
			return E('div', { class: 'cbi-section' }, [
				E('h2', { style: 'margin:0' }, 'SingBox-Lite'),
				E('p', { style: 'margin:0.2em 0 0.8em;color:#888' }, _('一款需求简单，可自定义恐龙抗狼学习工具。')),
				E('p', { id: 'sbl_status', style: 'font-weight:bold;font-style:italic;font-size:1.15em' }, _('Collecting data...'))
			]);
		};

		s = m.section(form.TypedSection);
		s.anonymous = true; s.addremove = false;
		s.render = function() {
			return tabBar([ [ 'route', _('路由') ], [ 'rule', _('规则') ], [ 'dns', _('DNS') ] ]);
		};

		// ---- route pane ----
		s = pane(m.section(form.NamedSection, 'main', 'main'), 'route');

		o = s.option(form.ListValue, 'mode', _('模式'));
		o.value('off', _('停用'));
		o.value('auto', _('自动模式'));
		o.value('global', _('全局'));
		o.default = 'off';
		o.description = _('自动模式：仅规则命中的流量走代理；全局：全部流量走代理');

		o = s.option(form.ListValue, 'manual_node', _('手动选节点'));
		o.depends('mode', 'auto');
		o.depends('mode', 'global');
		o.value('', _('URLTest 自动选择'));
		nodes.forEach(function(n) { o.value(n.tag, n.name); });
		o.description = _('留空为 URLTest 自动选择；选定节点后固定使用该节点');

		o = s.option(form.MultiValue, 'auto_nodes', _('自定义节点（URLTest 池）'));
		o.depends('mode', 'auto');
		// LuCI MultiValue throws on zero options (empty node list)
		if (!nodes.length) o.value('', _('（暂无节点）'));
		nodes.forEach(function(n) { o.value(n.tag, n.name); });
		o.description = _('勾选的节点组成 URLTest 自动选择池；不勾选 = 全部节点');

		o = s.option(form.ListValue, 'route_port_mode', _('路由端口'));
		o.depends('mode', 'auto');
		o.depends('mode', 'global');
		o.value('all', _('全部'));
		o.value('common', _('常用端口（绕过 P2P 流量）'));
		o.value('custom', _('自定义'));
		o.default = 'all'; o.rmempty = false;
		o.description = _('仅所选端口走代理，其余端口直连（自动/全局模式都生效）');

		o = s.option(form.Value, 'route_ports_custom', _('自定义端口'));
		o.depends('route_port_mode', 'custom');
		o.rmempty = false;
		o.description = _('多端口须用空格隔开，如 80 443 8080 8443');

		o = s.option(form.Value, 'urltest_interval', _('测速间隔（秒）'));
		o.depends('mode', 'auto');
		o.depends('mode', 'global');
		o.datatype = 'range(30,86400)';
		o.default = '300'; o.rmempty = false;
		o.description = _('URLTest 自动选择测速间隔，默认 300 秒（5 分钟），范围 30–86400');

		o = s.option(form.Flag, 'tls_fragment', _('分片'));
		o.depends('mode', 'auto');
		o.depends('mode', 'global');
		o.default = '0'; o.rmempty = false;
		o.description = _('TLS ClientHello 分片，仅对带 TLS 的节点生效');

		o = s.option(form.Flag, 'tls_insecure', _('TLS 跳过证书验证'));
		o.depends('mode', 'auto');
		o.depends('mode', 'global');
		o.default = '0'; o.rmempty = false;

		o = s.option(form.ListValue, 'transport_ua_mode', _('传输 User-Agent'));
		o.value('', _('默认（不修改）'));
		o.value('chrome', 'Chrome');
		o.value('edge', 'Edge');
		o.value('curl', 'curl');
		o.value('golang', 'Go');
		o.value('custom', _('自定义'));
		o.default = '';
		o.description = _('作用于节点 ws/grpc/httpupgrade 传输层，节点已带 UA 时不覆盖');
		o = s.option(form.Value, 'transport_ua_custom', _('自定义 User-Agent'));
		o.depends('transport_ua_mode', 'custom');
		o.placeholder = _('留空则不修改');

		o = s.option(form.Flag, 'ipv6_support', _('IPv6 支持'));
		o.default = '1'; o.rmempty = false;
		o.description = _('关闭时，对代理规则命中的站点返回空 AAAA，强制走 IPv4');

		o = s.option(form.ListValue, 'default_dns', _('默认 DNS'));
		o.value('223.5.5.5', '223.5.5.5（阿里）');
		o.value('119.29.29.29', '119.29.29.29（腾讯）');
		o.value('wan', _('路由器默认（WAN 获取）'));
		o.value('8.8.8.8', '8.8.8.8（Google）');
		o.value('custom', _('自定义'));
		o.default = '223.5.5.5';
		o.description = _('未命中 DNS 规则的查询使用；默认直连流量配国内 DNS，代理域名请在 DNS 标签单独设规则');
		o = s.option(form.Value, 'default_dns_custom', _('自定义默认 DNS'));
		o.depends('default_dns', 'custom');
		o.placeholder = _('如 180.184.1.1、https://example.com/dns-query、tls://8.8.8.8');
		o = s.option(form.ListValue, 'default_dns_via', _('默认 DNS 经由'));
		o.value('follow', _('跟随模式（自动直连/全局代理）'));
		o.value('direct', _('直连'));
		o.value('proxy', _('代理（自动池）'));
		nodes.forEach(function(n) { o.value('node:' + n.tag, _('节点：') + n.name); });
		o.default = 'follow';

		o = s.option(form.ListValue, 'domain_strategy', _('优先选择'));
		o.value('', _('默认'));
		o.value('prefer_ipv4', _('优先 IPv4'));
		o.value('prefer_ipv6', _('优先 IPv6'));
		o.default = '';


		var typeText = function(section_id) {
			var v = this.cfgvalue(section_id);
			return v === 'suffix' ? _('域名') : v;
		};
		var outText = function(section_id) {
			var v = this.cfgvalue(section_id);
			if (v === 'proxy') return _('代理');
			if (v === 'direct') return _('直连');
			if (v && v.indexOf('node:') === 0) return _('节点：') + v.substring(5);
			return v;
		};
		// ---- rule pane ----
		var s2 = pane(m.section(form.GridSection, 'rule', null), 'rule');
		s2.addremove = true; s2.anonymous = true; s2.sortable = true;
		o = s2.option(form.Flag, 'enabled', _('启用'));
		o.default = '1'; o.rmempty = false; o.editable = true;
		o = s2.option(form.Value, 'name', _('名称'));
		o.rmempty = false;
		o = s2.option(form.ListValue, 'type', _('类型'));
		o.value('geosite', _('geosite'));
		o.value('geoip', _('geoip'));
		o.value('suffix', _('域名'));
		o.default = 'geosite'; o.textvalue = typeText;
		o = s2.option(form.Value, 'value', _('值'));
		o.description = _('geosite 是域名分类、geoip 是 IP 段分类，名称来自 MetaCubeX/meta-rules-dat 规则库，只填名称（如 youtube、google、github），多个用空格分隔；域名只填域名（如 example.com，匹配它本身及全部子域名）。新填的 geosite/geoip 名称，需先到「资源管理」更新 geo 下载规则集'); o.modalonly = true;
		o.rmempty = false;
		o = s2.option(form.ListValue, 'outbound', _('出口'));
		o.value('proxy', _('代理（自动池）'));
		o.value('direct', _('直连'));
		nodes.forEach(function(n) { o.value('node:' + n.tag, _('节点：') + n.name); });
		o.default = 'proxy'; o.textvalue = outText;

		// ---- dns pane ----
		var s3 = pane(m.section(form.GridSection, 'dns_rule', null), 'dns');
		s3.addremove = true; s3.anonymous = true; s3.sortable = true;
		o = s3.option(form.Flag, 'enabled', _('启用'));
		o.default = '1'; o.rmempty = false; o.editable = true;
		o = s3.option(form.Value, 'name', _('名称'));
		o.rmempty = false;
		o = s3.option(form.ListValue, 'type', _('匹配类型'));
		o.value('geosite', _('geosite'));
		o.value('geoip', _('geoip'));
		o.value('suffix', _('域名'));
		o.default = 'geosite'; o.textvalue = typeText;
		o = s3.option(form.Value, 'value', _('匹配值'));
		o.description = _('与规则页相同：geosite/geoip 填分类名称（如 google、github，多个用空格分隔），域名填域名（如 example.com）；命中的域名用下方 DNS 服务器解析，与规则页的代理/直连相互独立'); o.modalonly = true;
		o.rmempty = false;
		o = s3.option(form.Value, 'server', _('DNS 服务器'));
		o.description = _('如 8.8.8.8、https://example.com/dns-query、tls://8.8.8.8'); o.modalonly = true;
		o.rmempty = false;
		o = s3.option(form.ListValue, 'via', _('经由'));
		o.value('proxy', _('代理（自动池）'));
		o.value('direct', _('直连'));
		nodes.forEach(function(n) { o.value('node:' + n.tag, _('节点：') + n.name); });
		o.default = 'proxy'; o.textvalue = outText;
		o = s3.option(form.ListValue, 'ua_mode', _('User-Agent'));
		o.value('chrome', _('默认（Chrome）'));
		o.value('edge', 'Edge');
		o.value('ios', 'iOS Safari');
		o.value('android', 'Android Chrome');
		o.value('custom', _('自定义'));
		o.default = 'chrome'; o.modalonly = true;
		o.description = _('仅对 https:// DoH 服务器生效');
		o = s3.option(form.Value, 'user_agent', _('自定义 User-Agent'));
		o.depends('ua_mode', 'custom'); o.modalonly = true;
		o.placeholder = _('留空使用默认 Chrome UA');

		applyTab();
		return m.render();
	}
});
