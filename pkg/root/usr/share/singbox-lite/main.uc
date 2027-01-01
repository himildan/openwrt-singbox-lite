#!/usr/bin/ucode
// singbox-lite backend: subscription update, config generation, resource update.
import { readfile, writefile, popen, mkdir, stat } from 'fs';
import { CONF, RUN_DIR, DEFAULT_CONFIG_DIR, LEGACY_NODES_FILE, CONFIG_FILE, CORE_LOG_FILE,
	uci, get_main, sections, log, log_disabled, ensure_dirs, chmod600,
	config_dir, nodes_file } from './common.uc';
import { parse_link, parse_subscription, b64d } from './parse.uc';

function shell_quote(s) {
	return "'" + replace('' + s, /'/g, "'\\''") + "'";
}

function sh(cmd) {
	let p = popen(cmd + ' 2>/dev/null');
	let out = p.read('all') || '';
	let rc = p.close();
	return { out, rc };
}

function sh_err(cmd) {
	let p = popen(cmd + ' 2>&1');
	let out = p.read('all') || '';
	let rc = p.close();
	return { out, rc };
}

// Unique-enough suffix for temp files (shell pid of a throwaway popen).
let _pid = null;
function pid_suffix() {
	if (!_pid) {
		let r = sh('echo $$');
		_pid = trim(r.out) || ('' + time());
	}
	return _pid;
}

// Serialize gen/update so concurrent runs cannot interleave writes to
// config.json/nodes.json (which made sing-box check read a half-written
// file). Atomic mkdir lock; stale locks (>15 min) are broken.
const LOCK_DIR = RUN_DIR + '/.main.lock';
function acquire_lock() {
	sh('mkdir -p ' + shell_quote(RUN_DIR));
	for (let i = 0; i < 180; i++) {
		if (mkdir(LOCK_DIR, 0755)) {
			writefile(LOCK_DIR + '/pid', pid_suffix());
			return true;
		}
		let st = stat(LOCK_DIR);
		if (st && time() - st.mtime > 900) {
			log('清除过期锁后重试');
			sh('rm -rf ' + shell_quote(LOCK_DIR));
			continue;
		}
		sh('sleep 1');
	}
	log('等待锁超时，放弃本次操作');
	return false;
}

function release_lock() {
	sh('rm -rf ' + shell_quote(LOCK_DIR));
}

function run_locked(fn) {
	if (!acquire_lock()) return false;
	let ok = false;
	try { ok = fn(); } catch (e) { log('操作异常: ' + e); ok = false; }
	release_lock();
	return ok;
}

// Task result for the UI (core/geo update buttons poll this via rpcd):
// state = running | done | latest | failed. Written to tmpfs RUN_DIR.
let task_state = null;
function write_task(name, state) {
	sh('mkdir -p ' + shell_quote(RUN_DIR));
	writefile(RUN_DIR + '/task-' + name + '.json',
		sprintf('%J', { state, time: time() }));
}
function run_task(name, fn) {
	let label = (name == 'core') ? '内核更新' : 'geo 更新';
	log(label + ': 开始检测');
	task_state = null;
	write_task(name, 'running');
	let ok = run_locked(fn);
	let state = ok ? (task_state || 'done') : 'failed';
	write_task(name, state);
	log(label + ': ' + (state == 'latest' ? '已是最新版本' :
		state == 'done' ? '完成' : '失败'));
	return ok;
}

// Mirror prefixes only proxy GitHub URLs; jsdelivr etc. go direct.
function apply_prefix(url, prefix) {
	if (!prefix) return url;
	if (match(url, /^https:\/\/(api\.)?github\.com\//) ||
	    match(url, /^https:\/\/raw\.githubusercontent\.com\//))
		return prefix + url;
	return url;
}

function fetch(url, proxy_prefix, timeout) {
	let full = apply_prefix(url, proxy_prefix);
	let r = sh(sprintf("curl -fsSL --max-time %d -A 'sing-box/1.14.11' %s", timeout || 30, shell_quote(full)));
	return (r.rc == 0 && length(r.out)) ? r.out : null;
}

// Retry through the running core (mixed inbound); exit = selected
// node/auto pool. Fails fast when the service is not running.
function fetch_via_proxy(url, timeout) {
	let r = sh(sprintf("curl -fsSL --max-time %d -A 'sing-box/1.14.11' -x socks5h://127.0.0.1:7890 %s",
		timeout || 15, shell_quote(url)));
	return (r.rc == 0 && length(r.out)) ? r.out : null;
}

function get_resource(u) {
	let res = {};
	u.foreach(CONF, 'resource', s => { res = s; });
	return res;
}

// Mirror prefix for core/geo downloads: preset or custom, '' = direct.
function update_prefix(res) {
	if (res.update_proxy_mode == 'ghproxy') return 'https://ghproxy.net/';
	if (res.update_proxy_mode == 'ghproxy2') return 'https://gh-proxy.com/';
	if (res.update_proxy_mode == 'custom') return res.update_proxy || '';
	// Legacy: a filled custom field without a mode still applies.
	return res.update_proxy || '';
}

function core_path(res) {
	let dir = (res && res.core_dir) || '/etc/singbox-lite';
	return dir + '/sing-box';
}

function save_nodes(nodes) {
	ensure_dirs();
	let file = nodes_file();
	let tmp = file + '.new.' + pid_suffix();
	writefile(tmp, sprintf('%J', nodes));
	chmod600(tmp);
	sh(sprintf('mv %s %s', shell_quote(tmp), shell_quote(file)));
	chmod600(file);
}

function load_nodes() {
	let file = nodes_file();
	let nodes = [];
	try { nodes = json(readfile(file) || '[]'); } catch (e) { nodes = []; }
	if (!length(nodes)) {
		// Migrate from the legacy tmpfs location into the config dir.
		for (let src in [DEFAULT_CONFIG_DIR + '/nodes.json', LEGACY_NODES_FILE]) {
			if (src == file) continue;
			try { nodes = json(readfile(src) || '[]'); } catch (e) { nodes = []; }
			if (length(nodes)) {
				save_nodes(nodes);
				log('节点已迁移到配置目录');
				if (src == LEGACY_NODES_FILE)
					sh('rm -f ' + shell_quote(LEGACY_NODES_FILE));
				break;
			}
		}
	}
	return nodes;
}

function clean_name(n) {
	let name = trim(replace('' + (n._name || n.server || n.type || '节点'), /[\r\n\t]+/g, ' '));
	return name || '节点';
}

function canon(v) {
	if (type(v) == 'array')
		return '[' + join(',', map(v, canon)) + ']';
	if (type(v) == 'object') {
		let ks = sort(keys(v));
		return '{' + join(',', map(ks, k => sprintf('%J:%s', k, canon(v[k])))) + '}';
	}
	return sprintf('%J', v);
}

// Dedup by full node content (name included); only tag/source are ignored,
// so same-uuid nodes differing in server/path/SNI/name all survive.
function node_key(n) {
	let o = { ...n };
	delete o._source; delete o.tag;
	return canon(o);
}

function dedup_nodes(nodes) {
	let seen = {}, out = [];
	for (let n in nodes) {
		n._name = clean_name(n);
		let key = node_key(n);
		if (seen[key]) continue;
		seen[key] = true;
		push(out, n);
	}
	return out;
}

function assign_tags(nodes) {
	let tags = { proxy: true, auto: true, direct: true, block: true };
	for (let n in nodes) {
		let tag = n._name, k = 2;
		while (tags[tag]) tag = n._name + '-' + (k++);
		tags[tag] = true;
		n.tag = tag;
	}
	return nodes;
}

// User-deleted nodes stay deleted across subscription updates, and the
// drag-sorted order is preserved (both stored as UCI lists on main).
function uci_list(main, key) {
	let v = main[key];
	if (type(v) == 'string') v = split(v, /[ \t]+/);
	return v || [];
}
function apply_node_prefs(nodes) {
	let main = get_main(uci());
	let deleted = {};
	for (let t in uci_list(main, 'deleted_nodes')) deleted[t] = true;
	nodes = filter(nodes, n => !deleted[n.tag]);
	let order = uci_list(main, 'node_order'), rank = {};
	for (let i = 0; i < length(order); i++) rank[order[i]] = i;
	return sort(nodes, (a, b) =>
		((a.tag in rank) ? rank[a.tag] : 9999) -
		((b.tag in rank) ? rank[b.tag] : 9999));
}

// Normalize user-entered domain suffixes: strip scheme, *. prefix,
// port and path, so '*.example.com' / 'https://example.com/x' both
// become 'example.com' (matches itself + all subdomains).
function suffix_list(value) {
	let out = [];
	for (let s0 in split(trim(value || ''), /[ \t,]+/)) {
		let s = lc(s0);
		s = replace(s, /^https?:\/\//, '');
		s = replace(s, /^\*\./, '');
		s = replace(s, /[\/:].*$/, '');
		s = replace(s, /^\.+/, '');
		if (s) push(out, s);
	}
	return out;
}

// ---- subscription update ----
// Per-subscription failure: keep only that subscription's old nodes,
// everything else still refreshes.
function update_subscriptions() {
	let u = uci();
	let subs = sections(u, 'subscription');
	let manual = sections(u, 'node');
	let all = [], seen = {};
	let configured = 0, failed = 0;
	let old_nodes = load_nodes();
	let keep_old = function(label) {
		failed++;
		for (let n in old_nodes) {
			if (n._source != label) continue;
			let key = node_key(n);
			if (seen[key]) continue;
			seen[key] = true;
			push(all, n);
		}
	};
	for (let s in subs) {
		if (!s.url) continue;
		configured++;
		let label = s.name || '未命名订阅';
		let body = fetch(s.url, '', 10);
		if (!body) {
			// Direct fetch failed: retry through the running core
			// (mixed inbound), exit = selected node/auto pool.
			let via = fetch_via_proxy(s.url, 15);
			if (via) {
				body = via;
				log('订阅直连失败，经代理更新成功: ' + label);
			}
		}
		if (!body) { log('订阅拉取失败，保留该订阅旧节点: ' + label); keep_old(label); continue; }
		let nodes = parse_subscription(body);
		if (!length(nodes)) { log('订阅解析为空，保留该订阅旧节点: ' + label); keep_old(label); continue; }
		let wl = trim(s.whitelist || '');
		let wl_re = null;
		if (wl) {
			try { wl_re = regexp(wl, 'i'); }
			catch (e) { log('白名单正则无效，保留该订阅旧节点: ' + label); wl_re = null; }
		}
		let kept = 0;
		for (let n in nodes) {
			n._name = clean_name(n);
			if (wl_re && !match(n._name, wl_re)) continue;
			kept++;
			let key = node_key(n);
			if (seen[key]) continue;
			seen[key] = true;
			n._source = label;
			push(all, n);
		}
		log(sprintf('订阅 %s: 解析 %d, 白名单保留 %d', label, length(nodes), kept));
		if (!kept) log('白名单未保留任何节点: ' + label);
	}
	let manual_lines = 0, manual_parsed = 0;
	for (let mn in manual) {
		for (let line in split(mn.link || '', /\r?\n/)) {
			if (!trim(line)) continue;
			manual_lines++;
			let n = parse_link(line);
			if (!n) continue;
			manual_parsed++;
			n._name = clean_name(n);
			let key = node_key(n);
			if (!seen[key]) { seen[key] = true; n._source = '手动'; push(all, n); }
		}
	}
	if (manual_lines && !manual_parsed) {
		log('手动节点解析为空，保留旧节点');
		return false;
	}
	if (!length(all)) { log('更新订阅: 没有可用节点，保留旧节点'); return false; }
	assign_tags(all);
	all = apply_node_prefs(all);
	if (!length(all)) { log('更新订阅: 节点均被删除，保留旧节点'); return false; }
	save_nodes(all);
	log(sprintf('节点总数 %d', length(all)));
	if (failed) log(sprintf('其中 %d 条订阅更新失败，已保留其旧节点', failed));
	return true;
}

// ---- geo resources ----
function download_file(url, path, prefix) {
	let tmp = path + '.new.' + pid_suffix();
	let r = sh(sprintf('wget -q --timeout=60 -O %s %s && test -s %s && mv %s %s',
		shell_quote(tmp), shell_quote(apply_prefix(url, prefix)),
		shell_quote(tmp), shell_quote(tmp), shell_quote(path)));
	if (r.rc == 0) return true;
	r = sh(sprintf('curl -fsSL --max-time 60 -x socks5h://127.0.0.1:7890 -o %s %s && test -s %s && mv %s %s',
		shell_quote(tmp), shell_quote(url),
		shell_quote(tmp), shell_quote(tmp), shell_quote(path)));
	if (r.rc == 0) log('直连下载失败，经代理成功: ' + url);
	return r.rc == 0;
}

// Like download_file, but returns 1 = changed, 0 = identical to the
// existing file (already latest), -1 = download failed (old kept).
function download_file_changed(url, path, prefix) {
	let tmp = path + '.new.' + pid_suffix();
	let r = sh(sprintf('wget -q --timeout=60 -O %s %s && test -s %s',
		shell_quote(tmp), shell_quote(apply_prefix(url, prefix)), shell_quote(tmp)));
	if (r.rc != 0) {
		r = sh(sprintf('curl -fsSL --max-time 60 -x socks5h://127.0.0.1:7890 -o %s %s && test -s %s',
			shell_quote(tmp), shell_quote(url), shell_quote(tmp)));
		if (r.rc == 0) log('直连下载失败，经代理成功: ' + url);
	}
	if (r.rc != 0) { sh('rm -f ' + shell_quote(tmp)); return -1; }
	if (sh(sprintf('cmp -s %s %s', shell_quote(tmp), shell_quote(path))).rc == 0) {
		sh('rm -f ' + shell_quote(tmp));
		return 0;
	}
	sh(sprintf('mv %s %s', shell_quote(tmp), shell_quote(path)));
	return 1;
}

function valid_geo_name(g) {
	return match(g, /^[a-z0-9][a-z0-9_-]*$/i) ? lc(g) : null;
}

// Returns { geosite: {...}, geoip: {...} } of rule-set names in use.
function needed_geo(u) {
	let need = { geosite: {}, geoip: {} };
	for (let r in [...sections(u, 'rule'), ...sections(u, 'dns_rule')]) {
		if (r.enabled == '0' || r.type == 'suffix') continue;
		let kind = r.type == 'geoip' ? 'geoip' : 'geosite';
		for (let g in split(trim(r.value || ''), /[ \t,]+/)) {
			let v = g && valid_geo_name(g);
			if (v) need[kind][v] = true;
			else if (g) log('忽略无效的 ' + kind + ' 名称: ' + g);
		}
	}
	return need;
}

function geo_url(kind, name) {
	return sprintf('https://fastly.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/%s/%s.srs',
		kind, name);
}

function ensure_geo(u, res) {
	let dir = res.geo_dir || '/etc/singbox-lite/geo';
	sh('mkdir -p ' + shell_quote(dir));
	let need = needed_geo(u);
	for (let kind in ['geosite', 'geoip']) {
		for (let g in need[kind]) {
			let path = dir + '/' + kind + '-' + g + '.srs';
			if (sh('test -s ' + shell_quote(path)).rc == 0) continue;
			if (!download_file(geo_url(kind, g), path, update_prefix(res))) {
				log(kind + ' 缺失且下载失败: ' + g);
				return false;
			}
			log(kind + ' 已补齐: ' + g);
		}
	}
	return true;
}

function update_geo() {
	let u = uci(), res = get_resource(u);
	let dir = res.geo_dir || '/etc/singbox-lite/geo';
	let prefix = update_prefix(res);
	sh('mkdir -p ' + shell_quote(dir));
	let ok = true, changed = 0;
	let need = needed_geo(u);
	for (let kind in ['geosite', 'geoip']) {
		for (let g in need[kind]) {
			let rc = download_file_changed(geo_url(kind, g),
				dir + '/' + kind + '-' + g + '.srs', prefix);
			if (rc < 0) {
				log(kind + ' 下载失败，保留旧文件: ' + g); ok = false;
			} else if (rc == 0) {
				log(kind + ' 已是最新: ' + g);
			} else {
				changed++;
				log(kind + ' 已更新: ' + g);
			}
		}
	}
	if (ok && !changed) task_state = 'latest';
	if (ok && changed) {
		let t = localtime(time());
		writefile(dir + '/version', sprintf('%04d-%02d-%02d %02d:%02d',
			t.year, t.mon, t.mday, t.hour, t.min));
	}
	return ok;
}

// ---- config generation ----
function split_host_port(hostport) {
	let m = match(hostport, /^\[([^\]]+)\](:(\d+))?$/);
	if (m) return [m[1], m[3] ? int(m[3]) : null];
	m = match(hostport, /^([^:]+):(\d+)$/);
	if (m) return [m[1], int(m[2])];
	return [hostport, null];
}

const UA_PRESETS = {
	chrome: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
	edge: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0',
	ios: 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1',
	android: 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
	curl: 'curl/8.0.0',
	golang: 'Go-http-client/2.0',
};
function resolve_ua(mode, custom, fallback) {
	if (mode == 'custom') return (custom && trim(custom)) || fallback;
	if (mode && UA_PRESETS[mode]) return UA_PRESETS[mode];
	return fallback;
}

function dns_server(spec, detour, ua) {
	// spec: 8.8.8.8 | host:port | https://host/path | tls://host | quic://host
	spec = replace(spec, /^(udp|dns):\/\//, '');
	// UDP DNS (plain or QUIC) cannot ride TCP-transport nodes (vless-ws
	// etc.): via proxy it silently times out and kills all resolution.
	// Convert to DoT over TCP through the same detour.
	if (detour && detour != 'direct' &&
	    !match(spec, /^https:\/\//) && !match(spec, /^tls:\/\//)) {
		log('DNS 经代理不支持 UDP，已转 tls://8.8.8.8: ' + spec);
		spec = 'tls://8.8.8.8';
	}
	let m = match(spec, /^https:\/\/([^\/]+)(\/.*)?$/);
	if (m) {
		let hp = split_host_port(m[1]);
		let srv = { type: 'https', server: hp[0], path: m[2] || '/dns-query' }; if (detour && detour != 'direct') srv.detour = detour;
		// Resolve the DoH hostname itself over IPv4: some DoH hosts
		// (EdgeOne) reject proxied IPv6 ingress with HTTP 567.
		if (!match(hp[0], /^[0-9.]+$/) && index(hp[0], ':') < 0) srv.domain_resolver = { server: 'bootstrap-dns', strategy: 'prefer_ipv4' };
		// Browser UA: some DoH frontends (EdgeOne) 567 non-browser clients.
		srv.headers = { 'User-Agent': ua || UA_PRESETS.chrome };
		if (hp[1]) srv.server_port = hp[1];
		if (!match(hp[0], /^[0-9.]+$/) && index(hp[0], ':') < 0)
			srv.tls = { enabled: true, server_name: hp[0] };
		return srv;
	}
	m = match(spec, /^(tls|quic):\/\/([^\/]+)/);
	if (m) {
		let hp = split_host_port(m[2]);
		let srv = { type: m[1], server: hp[0] }; if (detour && detour != 'direct') srv.detour = detour;
		if (!match(hp[0], /^[0-9.]+$/) && index(hp[0], ':') < 0) srv.domain_resolver = { server: 'bootstrap-dns', strategy: 'prefer_ipv4' };
		if (hp[1]) srv.server_port = hp[1];
		if (!match(hp[0], /^[0-9.]+$/) && index(hp[0], ':') < 0)
			srv.tls = { enabled: true, server_name: hp[0] };
		return srv;
	}
	let hp = split_host_port(spec);
	let srv = { type: 'udp', server: hp[0] }; if (detour && detour != 'direct') srv.detour = detour;
	if (hp[1]) srv.server_port = hp[1];
	return srv;
}

// Apply global TLS toggles to a cloned outbound. Nodes without tls are
// left untouched (no tls block is invented for them).
// URLTest probe interval in seconds (UI setting, default 300 = 5m).
function urltest_interval(main) {
	let sec = int(main.urltest_interval || 300);
	if (sec < 30) sec = 30;
	if (sec > 86400) sec = 86400;
	return sec + 's';
}

function apply_tls_opts(o, main) {
	// Some subscription JSON puts a tls block on outbounds that do not
	// accept one (shadowsocks/socks/http); sing-box check then fails
	// and the whole service stays down. Strip it for those types.
	if (o.type in { shadowsocks: true, socks: true, http: true })
		delete o.tls;
	if (type(o.tls) == 'object') {
		o.tls = { ...o.tls };
		if (main.tls_insecure == '1') o.tls.insecure = true;
		if (main.tls_fragment == '1') o.tls.fragment = true;
	}
	// Transport User-Agent (ws/grpc/httpupgrade): only when the node
	// does not already carry one.
	let tua = resolve_ua(main.transport_ua_mode, main.transport_ua_custom, null);
	if (tua && type(o.transport) == 'object' &&
	    o.transport.type in { ws: true, grpc: true, httpupgrade: true }) {
		o.transport = { ...o.transport };
		let hdrs = type(o.transport.headers) == 'object' ? { ...o.transport.headers } : {};
		let has_ua = false;
		for (let k in hdrs) if (lc(k) == 'user-agent') has_ua = true;
		if (!has_ua) { hdrs['User-Agent'] = tua; o.transport.headers = hdrs; }
	}
	return o;
}

// Rule outbound: 'direct' | 'proxy' (auto pool) | 'node:<tag>' pinned.
// A pinned node that disappeared falls back to the auto pool.
function resolve_outbound(v, tags) {
	if (v == 'direct') return 'direct';
	if (v && substr(v, 0, 5) == 'node:') {
		let t = substr(v, 5);
		if (t in tags) return t;
		log('指定节点不存在，回落自动池: ' + t);
	}
	return 'proxy';
}

// First WAN nameserver from netifd resolv file, null if none.
function wan_dns() {
	let content = readfile('/tmp/resolv.conf.d/resolv.conf.auto');
	if (!content) return null;
	for (let line in split(content, '\n')) {
		let m = match(trim(line), /^nameserver[ \t]+([^ \t]+)/);
		if (m && m[1] != '127.0.0.1' && m[1] != '::1') return m[1];
	}
	return null;
}

function generate() {
	let u = uci();
	let main = get_main(u);
	let res = get_resource(u);
	let nodes = load_nodes();
	if (!length(nodes)) { log('生成配置失败: 无节点'); return false; }
	if (!ensure_geo(u, res)) { log('生成配置失败: geo 文件不完整'); return false; }
	let geo_dir = res.geo_dir || '/etc/singbox-lite/geo';

	let tags = map(nodes, n => n.tag);
	// Empty manual_node means URLTest; a chosen node overrides it.
	let selected = (main.manual_node && (main.manual_node in tags)) ? main.manual_node : 'auto';
	// URLTest pool: user-checked nodes (auto_nodes UCI list); empty = all.
	let pool = [];
	let checked = main.auto_nodes;
	if (type(checked) == 'string') checked = split(checked, /[ \t,]+/);
	for (let t in (checked || []))
		if (t && (t in tags) && !(t in pool)) push(pool, t);
	if (!length(pool)) pool = tags;

	let outbounds = [
		{ type: 'selector', tag: 'proxy', outbounds: ['auto', ...tags], default: 'auto' },
		{ type: 'urltest', tag: 'auto', outbounds: pool,
			url: 'https://www.gstatic.com/generate_204',
			interval: urltest_interval(main), tolerance: 50 },
		{ type: 'direct', tag: 'direct' },
		{ type: 'block', tag: 'block' },
	];
	for (let n in nodes) {
		let o = { ...n };
		delete o._name; delete o._source;
		push(outbounds, apply_tls_opts(o, main));
	}

	// rules + rule-sets
	let rule_sets = [], route_rules = [
		{ action: 'sniff', timeout: '300ms' },
		{ protocol: 'dns', action: 'hijack-dns' },
		{ ip_is_private: true, outbound: 'direct' },
		// QUIC over tproxy stalls some mobile apps (Ali系);
		// reject UDP/443 so clients fall back to TCP at once.
		{ network: 'udp', port: 443, action: 'reject' },
	];
	// Routing ports (HomeProxy-style): only listed destination ports
	// may use the proxy; everything else goes direct, in auto and
	// global mode alike. DNS hijack above is unaffected.
	let route_ports = null;
	if (main.route_port_mode == 'common')
		route_ports = [22, 53, 80, 143, 443, 465, 587, 853, 873, 993,
			995, 5222, 8080, 8443, 9418];
	else if (main.route_port_mode == 'custom') {
		route_ports = [];
		for (let p0 in split(trim(main.route_ports_custom || ''), /[ \t,]+/)) {
			let p = int(p0);
			if (p >= 1 && p <= 65535 && !(p in route_ports))
				push(route_ports, p);
		}
		if (!length(route_ports)) route_ports = null;
	}
	if (route_ports)
		push(route_rules, { port: route_ports, invert: true, outbound: 'direct' });
	// Default DNS is a direct public resolver (no detour): returning
	// unmatched queries to dnsmasq added a hop that timed out under load.
	// dnsmasq (local-dns) is kept only for LAN names (my.router etc.).
	// Default DNS for unmatched queries: domestic resolver by default
	// (unmatched = direct traffic), user-configurable incl. WAN DNS.
	let def_spec = main.default_dns || '223.5.5.5';
	if (def_spec == 'custom') def_spec = trim(main.default_dns_custom || '') || '223.5.5.5';
	if (def_spec == 'wan') {
		def_spec = wan_dns();
		if (!def_spec) { def_spec = '223.5.5.5'; log('WAN DNS 读取失败，默认 DNS 回落 223.5.5.5'); }
	}
	let def_srv = dns_server(def_spec, resolve_outbound((!main.default_dns_via || main.default_dns_via == 'follow') ? (main.mode == 'global' ? 'proxy' : 'direct') : main.default_dns_via, tags), UA_PRESETS.chrome);
	def_srv.tag = 'direct-dns';
	// dnsmasq local address records (ad-block domains, my.router...)
	// must resolve via dnsmasq, else hijacked DNS bypasses them.
	let local_suffixes = ['router', 'lan', 'local', 'home.arpa'];
	try {
		u.load('dhcp');
		u.foreach('dhcp', 'dnsmasq', sec => {
			let addrs = sec.address;
			if (type(addrs) == 'string') addrs = [addrs];
			for (let a in (addrs || [])) {
				let parts = split(a, '/');
				for (let i = 1; i < length(parts) - 1; i++)
					if (parts[i] && !(parts[i] in local_suffixes))
						push(local_suffixes, parts[i]);
			}
		});
	} catch (e) {}
	let dns_rules = [
		// iOS HTTPS/SVCB queries stall 10s+ on some resolvers and
		// apps wait for them; reject so clients fall back at once.
		{ query_type: ['HTTPS', 'SVCB'], action: 'reject' },
		{ domain_suffix: local_suffixes, server: 'local-dns' },
	], dns_servers = [
		{ type: 'udp', tag: 'local-dns', server: '127.0.0.1', server_port: 53 },
		// Bootstrap: resolves node/DoH hostnames direct, never via proxy
		// (cold start would deadlock waiting on itself).
		{ type: 'udp', tag: 'bootstrap-dns', server: '223.5.5.5', server_port: 53 },
		def_srv,
	];
	let need_sets = {};   // 'geosite-google' -> { kind, name }
	for (let r in sections(u, 'rule')) {
		if (r.enabled == '0') continue;
		let ob = resolve_outbound(r.outbound, tags);
		if (r.type == 'suffix') {
			push(route_rules, { domain_suffix: suffix_list(r.value), outbound: ob });
		} else {
			let kind = r.type == 'geoip' ? 'geoip' : 'geosite';
			for (let g0 in split(trim(r.value || ''), /[ \t,]+/)) {
				let g = g0 && valid_geo_name(g0);
				if (!g) continue;
				need_sets[kind + '-' + g] = { kind, name: g };
				push(route_rules, { rule_set: kind + '-' + g, outbound: ob });
			}
		}
	}
	let dns_idx = 0;
	for (let d in sections(u, 'dns_rule')) {
		if (d.enabled == '0' || !d.server) continue;
		let tag = 'dns-' + (dns_idx++);
		let srv = dns_server(trim(d.server), resolve_outbound(d.via, tags), resolve_ua(d.ua_mode, d.user_agent, UA_PRESETS.chrome));
		srv.tag = tag;
		push(dns_servers, srv);
		if (d.type == 'suffix') {
			push(dns_rules, { domain_suffix: suffix_list(d.value), server: tag });
		} else {
			let kind = d.type == 'geoip' ? 'geoip' : 'geosite';
			for (let g0 in split(trim(d.value || ''), /[ \t,]+/)) {
				let g = g0 && valid_geo_name(g0);
				if (!g) continue;
				need_sets[kind + '-' + g] = { kind, name: g };
				push(dns_rules, { rule_set: kind + '-' + g, server: tag });
			}
		}
	}
	for (let set_tag in need_sets) {
		push(rule_sets, { type: 'local', tag: set_tag, format: 'binary',
			path: geo_dir + '/' + set_tag + '.srs' });
	}
	// AAAA empty answer for proxied rules when IPv6 support is off
	if (main.ipv6_support != '1' && main.mode == 'global') {
		unshift(dns_rules, { query_type: ['AAAA'],
			action: 'predefined', rcode: 'NOERROR', answer: [] });
	} else if (main.ipv6_support != '1') {
		let proxied_sets = [], proxied_suffixes = [];
		for (let r in sections(u, 'rule')) {
			if (r.enabled == '0' || r.outbound == 'direct') continue;
			if (r.type == 'suffix')
				for (let s in suffix_list(r.value)) push(proxied_suffixes, s);
			else if (r.type != 'geoip')
				for (let g0 in split(trim(r.value || ''), /[ \t,]+/)) {
					let g = g0 && valid_geo_name(g0);
					if (g) push(proxied_sets, 'geosite-' + g);
				}
		}
		if (length(proxied_suffixes))
			unshift(dns_rules, { query_type: ['AAAA'], domain_suffix: proxied_suffixes,
				action: 'predefined', rcode: 'NOERROR', answer: [] });
		if (length(proxied_sets))
			unshift(dns_rules, { query_type: ['AAAA'], rule_set: proxied_sets,
				action: 'predefined', rcode: 'NOERROR', answer: [] });
	}

	let dns = {
		servers: dns_servers,
		rules: dns_rules,
		final: 'direct-dns',
	};
	if (main.domain_strategy && main.domain_strategy != 'default')
		dns.strategy = main.domain_strategy;

	let config = {
		log: { level: log_disabled() ? 'error' : 'warn', timestamp: true, output: CORE_LOG_FILE },
		dns,
		inbounds: [
			{ type: 'tproxy', tag: 'tproxy-in', listen: '::', listen_port: 7893,
				udp_timeout: '5m' },
			{ type: 'mixed', tag: 'mixed-in', listen: '127.0.0.1', listen_port: 7890 },
		],
		outbounds,
		route: {
			rules: route_rules,
			rule_set: rule_sets,
			final: main.mode == 'global' ? 'proxy' : 'direct',
			auto_detect_interface: true,
			default_domain_resolver: 'bootstrap-dns',
		},
		experimental: {
			// cache.db lives in RUN_DIR (/var/run, tmpfs): frequent
			// writes hit RAM only, never overlay/USB storage.
			cache_file: { enabled: true, path: RUN_DIR + '/cache.db' },
			clash_api: { external_controller: '127.0.0.1:9090' },
		},
	};
	ensure_dirs();
	let tmp_config = CONFIG_FILE + '.new.' + pid_suffix();
	writefile(tmp_config, sprintf('%J', config));
	chmod600(tmp_config);
	let chk = sh_err(sprintf('%s check -c %s',
		shell_quote(core_path(res)), shell_quote(tmp_config)));
	if (chk.rc != 0) {
		log('sing-box check 失败，保留旧配置: ' +
			substr(trim(replace(chk.out, /[\r\n]+/g, ' ')), 0, 500));
		sh('rm -f ' + shell_quote(tmp_config));
		return false;
	}
	sh(sprintf('mv %s %s', shell_quote(tmp_config), shell_quote(CONFIG_FILE)));
	chmod600(CONFIG_FILE);
	if ((readfile(RUN_DIR + '/selected') || '') != selected)
		writefile(RUN_DIR + '/selected', selected);
	log('配置生成成功');
	return true;
}

// Minimal one-node config so latency tests work while the service is off.
function write_test_config(tag, port, path) {
	let node = null;
	for (let n in load_nodes()) if (n.tag == tag) node = n;
	if (!node) return false;
	let outbound = { ...node };
	delete outbound._name; delete outbound._source;
	apply_tls_opts(outbound, get_main(uci()));
	let config = {
		log: { level: 'error', timestamp: true },
		dns: {
			servers: [{ type: 'udp', tag: 'direct-dns', server: '223.5.5.5',
				server_port: 53 }],
			final: 'direct-dns',
		},
		inbounds: [{ type: 'mixed', tag: 'mixed-in', listen: '127.0.0.1',
			listen_port: int(port) }],
		outbounds: [outbound, { type: 'direct', tag: 'direct' }],
		route: { final: outbound.tag, default_domain_resolver: 'direct-dns' },
	};
	writefile(path, sprintf('%J', config));
	chmod600(path);
	return true;
}


// OpenWrt arch -> sing-box release asset arch (musl builds only).
function detect_core_arch() {
	let rel = readfile('/etc/openwrt_release') || '';
	let m = match(rel, /DISTRIB_ARCH='([^']+)'/);
	let arch = m ? m[1] : '';
	if (index(arch, 'aarch64') == 0) return 'arm64-musl';
	if (index(arch, 'x86_64') == 0) return 'amd64-musl';
	if (index(arch, 'riscv64') == 0) return 'riscv64-musl';
	if (index(arch, 'loongarch64') == 0) return 'loong64-musl';
	if (match(arch, /^arm_cortex-a(7|9|15)/)) return 'armv7-musl';
	if (match(arch, /^arm_cortex-a(5|8)/)) return 'armv6-musl';
	if (index(arch, 'arm_arm926') == 0) return 'armv5-musl';
	if (index(arch, 'mipsel') == 0)
		return index(arch, 'softfloat') >= 0 ? 'mipsle-softfloat-musl' : 'mipsle-musl';
	if (index(arch, 'mips64el') == 0) return 'mips64le-musl';
	if (index(arch, 'mips64') == 0) return 'mips64-musl';
	if (index(arch, 'mips') == 0)
		return index(arch, 'softfloat') >= 0 ? 'mips-softfloat-musl' : 'mips-musl';
	return null;
}

// ---- core update (keeps the previous binary for rollback) ----
function update_core() {
	let u = uci(), res = get_resource(u);
	let dir = res.core_dir || '/etc/singbox-lite';
	let prefix = update_prefix(res);
	sh('mkdir -p ' + shell_quote(dir));
	let api = fetch('https://api.github.com/repos/SagerNet/sing-box/releases/latest', '');
	if (!api && prefix)
		api = fetch('https://api.github.com/repos/SagerNet/sing-box/releases/latest', prefix);
	if (!api)
		api = fetch_via_proxy('https://api.github.com/repos/SagerNet/sing-box/releases/latest', 15);
	if (!api) { log('内核更新: 查询版本失败'); return false; }
	let rel = null;
	try { rel = json(api); } catch (e) {}
	if (!rel || !rel.tag_name) { log('内核更新: 版本解析失败'); return false; }
	let ver = replace(rel.tag_name, /^v/, '');
	let cur = trim(readfile(dir + '/version') || '');
	// Reuse the arch that already produced a working binary; only
	// re-detect when there is no record or the current binary fails.
	let arch = res.core_arch || null;
	let core_ok = sh(shell_quote(dir + '/sing-box') + ' version >/dev/null 2>&1').rc == 0;
	if (!arch || !core_ok) {
		arch = detect_core_arch();
		if (!arch) { log('内核更新: 无法识别设备架构'); return false; }
		log('识别设备架构: ' + arch);
	}
	if (cur == ver && core_ok) {
		log('内核已是最新版本 ' + ver);
		task_state = 'latest';
		return true;
	}
	let asset = sprintf('sing-box-%s-linux-%s.tar.gz', ver, arch);
	let url = null;
	for (let a in (rel.assets || []))
		if (a.name == asset) url = a.browser_download_url;
	if (!url) { log('内核更新: 发布中无 ' + asset); return false; }
	log('下载 sing-box ' + ver + ' (' + arch + ')');
	let tarball = '/tmp/sing-box-' + pid_suffix() + '.tar.gz';
	let r = sh(sprintf('curl -fsSL --max-time 600 -o %s %s',
		shell_quote(tarball), shell_quote(apply_prefix(url, prefix))));
	if (r.rc != 0) {
		log('内核直连下载失败，经代理重试');
		r = sh(sprintf('curl -fsSL --max-time 600 -x socks5h://127.0.0.1:7890 -o %s %s',
			shell_quote(tarball), shell_quote(url)));
	}
	if (r.rc != 0) { sh('rm -f ' + shell_quote(tarball)); log('内核下载失败，保留旧内核'); return false; }
	r = sh_err(sprintf('tar -xzf %s -C /tmp && cp %s %s && chmod +x %s && %s version',
		shell_quote(tarball),
		shell_quote(sprintf('/tmp/sing-box-%s-linux-%s/sing-box', ver, arch)),
		shell_quote(dir + '/sing-box.new.' + pid_suffix()),
		shell_quote(dir + '/sing-box.new.' + pid_suffix()),
		shell_quote(dir + '/sing-box.new.' + pid_suffix())));
	// Clean tmpfs: tarball + extracted dir must not linger on 512MB RAM.
	sh(sprintf('rm -rf %s %s', shell_quote(tarball),
		shell_quote(sprintf('/tmp/sing-box-%s-linux-%s', ver, arch))));
	if (r.rc != 0 || index(r.out, ver) < 0) { log('内核解压/校验失败，保留旧内核'); return false; }
	sh(sprintf('test -x %s && cp -a %s %s',
		shell_quote(dir + '/sing-box'), shell_quote(dir + '/sing-box'),
		shell_quote(dir + '/sing-box.old')));
	sh(sprintf('mv %s %s', shell_quote(dir + '/sing-box.new.' + pid_suffix()), shell_quote(dir + '/sing-box')));
	if (length(load_nodes()) && !generate()) {
		log('新内核配置校验失败，回滚旧内核');
		sh(sprintf('test -x %s && mv %s %s',
			shell_quote(dir + '/sing-box.old'), shell_quote(dir + '/sing-box.old'),
			shell_quote(dir + '/sing-box')));
		generate();
		return false;
	}
	writefile(dir + '/version', ver);
	// Remember the proven arch so later updates skip detection.
	let u2 = uci();
	u2.set(CONF, 'resource', 'core_arch', arch);
	u2.commit(CONF);
	log('内核已更新到 ' + ver);
	return true;
}



// Router has no base64(1); encode in ucode (decode reuses parse.uc b64d).
function b64e(s) {
	const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
	let out = '';
	for (let i = 0; i < length(s); i += 3) {
		let a = ord(substr(s, i, 1));
		let b = i + 1 < length(s) ? ord(substr(s, i + 1, 1)) : 0;
		let c = i + 2 < length(s) ? ord(substr(s, i + 2, 1)) : 0;
		out += substr(B64, a >> 2, 1) + substr(B64, ((a & 3) << 4) | (b >> 4), 1) +
			(i + 1 < length(s) ? substr(B64, ((b & 15) << 2) | (c >> 6), 1) : '=') +
			(i + 2 < length(s) ? substr(B64, c & 63, 1) : '=');
	}
	return out;
}

// ---- data backup / restore -------------------------------------------
// One JSON file holding every UCI section plus nodes.json, so a fresh
// install can be restored in one upload. Contains subscription URLs
// and node credentials: the UI warns the user to keep it private.
function collect_backup() {
	let u = uci(), all = u.get_all(CONF) || {}, secs = [];
	for (let name in all) {
		let sec = all[name], opts = {};
		for (let k in sec) {
			if (substr(k, 0, 1) == '.') continue;
			if (k == 'config_dir') continue; // removed in v0.5.4
			opts[k] = sec[k];
		}
		push(secs, { type: sec['.type'], name: sec['.anonymous'] ? '' : name,
			index: sec['.index'] || 0, options: opts });
	}
	sort(secs, (a, b) => a.index - b.index);
	for (let sec in secs) delete sec.index;
	let t = localtime(time());
	return { app: 'singbox-lite', backup_version: 1,
		time: sprintf('%04d-%02d-%02d %02d:%02d:%02d', t.year, t.mon, t.mday, t.hour, t.min, t.sec),
		sections: secs, nodes: load_nodes() };
}

function restore_backup(data) {
	if (!data || data.app != 'singbox-lite' || type(data.sections) != 'array')
		return false;
	// keep a copy of the current data next to nodes.json for rollback
	ensure_dirs();
	let prev = config_dir() + '/backup-before-restore.json';
	writefile(prev, sprintf('%J', collect_backup()));
	chmod600(prev);
	let u = uci(), all = u.get_all(CONF) || {};
	for (let name in all) u.delete(CONF, name);
	for (let sec in data.sections) {
		if (!sec.type) continue;
		// ucode add() ignores a name argument (creates anonymous);
		// named sections (main/resource) need set(conf, name, type),
		// otherwise LuCI NamedSection cannot find them.
		let name = sec.name ? (u.set(CONF, sec.name, sec.type), sec.name) : u.add(CONF, sec.type);
		if (!name) continue;
		for (let k in (sec.options || {})) {
			if (k == 'config_dir') continue; // old backups may carry it
			u.set(CONF, name, k, sec.options[k]);
		}
	}
	u.commit(CONF);
	ensure_dirs();
	save_nodes(type(data.nodes) == 'array' ? data.nodes : []);
	log('数据已恢复（备份时间 ' + (data.time || '未知') + '）');
	return true;
}

let cmd = ARGV[0] || '';
if (cmd == 'update-sub') {
	log('订阅更新: 开始');
	let ok = run_locked(update_subscriptions);
	log('订阅更新: ' + (ok ? '完成' : '失败，保留旧节点'));
	exit(ok ? 0 : 1);
}
else if (cmd == 'gen') exit(run_locked(generate) ? 0 : 1);
else if (cmd == 'update-core') exit(run_task('core', update_core) ? 0 : 1);
else if (cmd == 'update-geo') exit(run_task('geo', update_geo) ? 0 : 1);
else if (cmd == 'test-config') exit(write_test_config(ARGV[1], ARGV[2], ARGV[3]) ? 0 : 1);
else if (cmd == 'nodes') print(sprintf('%J', load_nodes()));
else if (cmd == 'delete-node') {
	let tag = ARGV[1] || '';
	if (!tag) exit(1);
	let u = uci(), main = get_main(u);
	let deleted = uci_list(main, 'deleted_nodes');
	if (!(tag in deleted)) push(deleted, tag);
	u.set(CONF, main['.name'], 'deleted_nodes', deleted);
	u.commit(CONF);
	save_nodes(filter(load_nodes(), n => n.tag != tag));
	log('已删除节点: ' + tag);
}
else if (cmd == 'clear-nodes') {
	// Clear the current list only -- NOT the deleted list, so a
	// subscription update / re-adding manual nodes restores them.
	// Also drop stale pool/manual selections referencing gone nodes.
	let u = uci(), main = get_main(u);
	u.set(CONF, main['.name'], 'auto_nodes', []);
	u.set(CONF, main['.name'], 'manual_node', '');
	u.commit(CONF);
	save_nodes([]);
	log('已清除全部节点');
}
else if (cmd == 'set-order') {
	let order = [];
	try { order = json(readfile('/dev/stdin') || '[]'); } catch (e) {}
	let u = uci(), main = get_main(u);
	u.set(CONF, main['.name'], 'node_order', order);
	u.commit(CONF);
	save_nodes(apply_node_prefs(load_nodes()));
}
else if (cmd == 'list-subs') {
	let out = [];
	for (let s in sections(uci(), 'subscription'))
		push(out, { section: s['.name'], name: s.name || '',
			url: s.url || '', whitelist: s.whitelist || '' });
	print(sprintf('%J', { subs: out }));
}
else if (cmd == 'save-sub') {
	// ARGV: section name url whitelist (empty section = add). Plain
	// args, not nested JSON: rpcd/jshn mangles nested JSON strings.
	let section = ARGV[1] || '', name = ARGV[2] || '',
		url = ARGV[3] || '', whitelist = ARGV[4] || '';
	if (!url) exit(1);
	let u = uci();
	let sec = section || u.add(CONF, 'subscription');
	u.set(CONF, sec, 'name', name || '未命名订阅');
	u.set(CONF, sec, 'url', url);
	u.set(CONF, sec, 'whitelist', whitelist);
	u.commit(CONF);
	log('订阅已保存: ' + (name || '未命名订阅'));
}
else if (cmd == 'delete-sub') {
	let u = uci();
	u.delete(CONF, ARGV[1]);
	u.commit(CONF);
	log('订阅已删除');
}
else if (cmd == 'add-manual') {
	// stdin: links, one per line; each gets its own section so a
	// single entry can be deleted without touching the others
	let u = uci(), count = 0;
	for (let line in split(readfile('/dev/stdin') || '', /\r?\n/)) {
		if (!trim(line)) continue;
		let sec = u.add(CONF, 'node');
		u.set(CONF, sec, 'link', trim(line));
		count++;
	}
	u.commit(CONF);
	log(sprintf('手动节点已添加 %d 条', count));
}
else if (cmd == 'delete-manual') {
	// ARGV: section index -- remove only that line; drop the section
	// when it becomes empty
	let u = uci(), sec = ARGV[1], idx = int(ARGV[2] || 0);
	let link = u.get(CONF, sec, 'link') || '';
	let lines = split(link, /\r?\n/);
	let kept = [];
	for (let i = 0; i < length(lines); i++)
		if (i != idx && trim(lines[i])) push(kept, lines[i]);
	if (length(kept)) u.set(CONF, sec, 'link', join('\n', kept));
	else u.delete(CONF, sec);
	u.commit(CONF);
	log('手动节点已删除一条');
}
else if (cmd == 'manual-nodes') {
	// Parsed manual-node summary for the UI table (never the raw link).
	let out = [];
	for (let mn in sections(uci(), 'node')) {
		let idx = 0;
		for (let line in split(mn.link || '', /\r?\n/)) {
			let my_idx = idx++;
			if (!trim(line)) continue;
			let n = parse_link(line);
			if (n) push(out, { section: mn['.name'], index: my_idx, ok: true,
				name: clean_name(n), type: n.type,
				server: n.server, port: n.server_port });
			else push(out, { section: mn['.name'], index: my_idx, ok: false,
				name: '（无法解析）', type: '-', server: '-', port: '' });
		}
	}
	print(sprintf('%J', { manual: out }));
}
else if (cmd == 'parse-test') {
	// Offline check: parse stdin subscription body, dedup, print count+tags.
	let nodes = assign_tags(dedup_nodes(parse_subscription(readfile('/dev/stdin') || '')));
	print(sprintf('%J\n', { count: length(nodes), tags: map(nodes, n => n.tag) }));
}
else if (cmd == 'backup') print(sprintf('%J', collect_backup()));
else if (cmd == 'backup-b64') print(b64e(sprintf('%J', collect_backup())));
else if (cmd == 'restore-b64') {
	let data = null;
	try { data = json(b64d(readfile('/dev/stdin') || '')); } catch (e) {}
	exit(restore_backup(data) ? 0 : 1);
}
else if (cmd == 'restore') {
	let data = null;
	try { data = json(readfile('/dev/stdin') || ''); } catch (e) {}
	exit(restore_backup(data) ? 0 : 1);
}
else { print('usage: main.uc update-sub|gen|update-core|update-geo|test-config|nodes|parse-test\n'); exit(1); }
