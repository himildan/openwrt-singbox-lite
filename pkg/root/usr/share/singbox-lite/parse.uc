// Parse proxy share links / subscription content into sing-box outbounds.
import { urldecode, parse_query } from './common.uc';

const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
export function b64d(s) {
	s = replace(s || '', /[^A-Za-z0-9+\/=_-]/g, '');
	s = replace(replace(s, /-/g, '+'), /_/g, '/');
	while (length(s) % 4) s += '=';
	let out = '', buf = 0, bits = 0;
	for (let i = 0; i < length(s); i++) {
		let c = substr(s, i, 1);
		if (c == '=') break;
		let v = index(B64, c);
		if (v < 0) continue;
		buf = (buf << 6) | v; bits += 6;
		if (bits >= 8) { bits -= 8; out += chr((buf >> bits) & 0xff); }
	}
	return out;
}

function tls_opts(q, server) {
	let tls = { enabled: true, server_name: q.sni || q.host || server };
	if (q.allowInsecure == '1' || q.insecure == '1') tls.insecure = true;
	if (q.fp) tls.utls = { enabled: true, fingerprint: q.fp };
	if (q.alpn) tls.alpn = split(q.alpn, ',');
	return tls;
}

function transport(q) {
	if (q.type == 'ws') return { type: 'ws', path: q.path || '/', headers: q.host ? { Host: q.host } : null };
	if (q.type == 'grpc') return { type: 'grpc', service_name: q.serviceName || '' };
	if (q.type == 'httpupgrade') return { type: 'httpupgrade', path: q.path || '/', host: q.host || null };
	return null;
}

function clean(o) {
	for (let k in o) if (o[k] == null) delete o[k];
	return o;
}

// Returns outbound object or null. tag is set by caller.
export function parse_link(link) {
	link = trim(link || '');
	if (!link) return null;
	let m = match(link, /^([a-z0-9]+):\/\/(.+)$/);
	if (!m) return null;
	let scheme = m[1], rest = m[2];

	if (scheme == 'vmess') {
		let j = null;
		try { j = json(b64d(rest)); } catch (e) { return null; }
		if (!j || !j.add) return null;
		let o = { type: 'vmess', server: j.add, server_port: int(j.port),
			uuid: j.id, security: j.scy || 'auto', alter_id: int(j.aid || 0),
			_name: j.ps || j.add };
		if (j.tls == 'tls') o.tls = tls_opts({ sni: j.sni, host: j.host, fp: j.fp, alpn: j.alpn }, j.add);
		let tr = transport({ type: j.net, path: j.path, host: j.host, serviceName: j.path });
		if (tr) o.transport = clean(tr);
		return o;
	}

	let name = '';
	let hash = index(rest, '#');
	if (hash >= 0) { name = urldecode(substr(rest, hash + 1)); rest = substr(rest, 0, hash); }
	let q = {};
	let qi = index(rest, '?');
	if (qi >= 0) { q = parse_query(substr(rest, qi + 1)); rest = substr(rest, 0, qi); }

	if (scheme == 'ss') {
		// ss://base64(method:password)@host:port or ss://method:password@host:port
		let at = rindex(rest, '@');
		if (at < 0) return null;
		let userinfo = substr(rest, 0, at), hostport = substr(rest, at + 1);
		if (!index(userinfo, ':') && index(userinfo, ':') != 0) userinfo = b64d(userinfo);
		if (index(userinfo, ':') < 0) userinfo = b64d(userinfo);
		let ci = index(userinfo, ':');
		let hp = match(hostport, /^\[?([^\]]+)\]?:(\d+)$/);
		if (ci < 0 || !hp) return null;
		let o = { type: 'shadowsocks', server: hp[1], server_port: int(hp[2]),
			method: urldecode(substr(userinfo, 0, ci)),
			password: urldecode(substr(userinfo, ci + 1)), _name: name || hp[1] };
		if (q.plugin) {
			// plugin=v2ray-plugin;mode=websocket;host=..;path=..;tls
			let semi = index(q.plugin, ';');
			if (semi >= 0) {
				o.plugin = substr(q.plugin, 0, semi);
				o.plugin_opts = substr(q.plugin, semi + 1);
			} else o.plugin = q.plugin;
		}
		return o;
	}

	let at = rindex(rest, '@');
	if (at < 0) return null;
	let userinfo = urldecode(substr(rest, 0, at));
	let hp = match(substr(rest, at + 1), /^\[?([^\]]+)\]?:(\d+)$/);
	if (!hp) return null;
	let server = hp[1], port = int(hp[2]);

	if (scheme == 'vless') {
		let o = { type: 'vless', server, server_port: port, uuid: userinfo, _name: name || server };
		if (q.flow) o.flow = q.flow;
		if (q.security == 'tls' || q.security == 'reality') {
			o.tls = tls_opts(q, server);
			if (q.security == 'reality')
				o.tls.reality = { enabled: true, public_key: q.pbk || '', short_id: q.sid || '' };
		}
		let tr = transport(q);
		if (tr) o.transport = clean(tr);
		if (q.packetEncoding) o.packet_encoding = q.packetEncoding;
		return o;
	}
	if (scheme == 'trojan') {
		let o = { type: 'trojan', server, server_port: port, password: userinfo,
			tls: tls_opts(q, server), _name: name || server };
		let tr = transport(q);
		if (tr) o.transport = clean(tr);
		return o;
	}
	if (scheme == 'hysteria2' || scheme == 'hy2') {
		let o = { type: 'hysteria2', server, server_port: port, password: userinfo,
			tls: tls_opts(q, server), _name: name || server };
		if (q.obfs) { o.obfs = { type: q.obfs, password: q['obfs-password'] || '' }; }
		return o;
	}
	if (scheme == 'tuic') {
		let parts = split(userinfo, ':', 2);
		return { type: 'tuic', server, server_port: port, uuid: parts[0],
			password: parts[1] || '', tls: tls_opts(q, server),
			congestion_control: q.congestion_control || 'bbr', _name: name || server };
	}
	return null;
}

// Parse subscription body (base64 blob, plain links, or sing-box JSON).
const SKIP_TYPES = { direct: true, block: true, selector: true, urltest: true, dns: true };

function outbounds_from_json(j) {
	let list = [];
	if (type(j) == 'array') list = j;
	else if (type(j) == 'object')
		list = [...(j.outbounds || []), ...(j.endpoints || [])];
	let out = [];
	for (let o in list) {
		if (type(o) != 'object' || !o.type || SKIP_TYPES[o.type]) continue;
		// Keep every node outbound as-is (same uuid, different
		// server/path/SNI are distinct nodes); tag becomes the name.
		o._name = o.tag || o.server || o.type;
		push(out, o);
	}
	return out;
}

// ---- Clash/mihomo YAML subscriptions ----
function yaml_scalar(v) {
	v = trim(v || '');
	if ((substr(v,0,1) == '"' && substr(v,length(v)-1,1) == '"') ||
	    (substr(v,0,1) == "'" && substr(v,length(v)-1,1) == "'"))
		v = substr(v, 1, length(v) - 2);
	return v;
}
function split_top(s, sep) {
	let out = [], cur = '', depth = 0, quote = '';
	for (let i = 0; i < length(s); i++) {
		let c = substr(s, i, 1);
		if (quote) { cur += c; if (c == quote) quote = ''; continue; }
		if (c == '"' || c == "'") { quote = c; cur += c; continue; }
		if (c == '{' || c == '[') depth++;
		if (c == '}' || c == ']') depth--;
		if (c == sep && depth == 0) { push(out, cur); cur = ''; continue; }
		cur += c;
	}
	if (trim(cur)) push(out, cur);
	return out;
}
function parse_flow_map(s) {
	// {k: v, k2: {..}, k3: [..]} -> flat object, nested as k2.sub
	let o = {};
	s = trim(s);
	if (substr(s,0,1) == '{') s = substr(s, 1, length(s) - 2);
	for (let part in split_top(s, ',')) {
		let ci = index(part, ':');
		if (ci < 0) continue;
		let k = yaml_scalar(substr(part, 0, ci));
		let v = trim(substr(part, ci + 1));
		if (substr(v,0,1) == '{') {
			let sub = parse_flow_map(v);
			for (let sk in keys(sub)) o[k + '.' + sk] = sub[sk];
		} else o[k] = yaml_scalar(v);
	}
	return o;
}
function clash_to_outbound(p) {
	let t = p.type, server = p.server, port = int(p.port || 0);
	if (!t || !server || !port) return null;
	let o = { server, server_port: port, _name: p.name || server };
	let tls = null;
	if (p.tls == 'true' || p['reality-opts.public-key'] ||
	    t == 'trojan' || t == 'hysteria2' || t == 'tuic') {
		tls = { enabled: true,
			server_name: p.servername || p.sni || server };
		if (p['skip-cert-verify'] == 'true') tls.insecure = true;
		if (p['client-fingerprint'])
			tls.utls = { enabled: true, fingerprint: p['client-fingerprint'] };
		if (p['reality-opts.public-key'])
			tls.reality = { enabled: true,
				public_key: p['reality-opts.public-key'],
				short_id: p['reality-opts.short-id'] || '' };
	}
	let transport = null;
	if (p.network == 'ws')
		transport = { type: 'ws', path: p['ws-opts.path'] || '/',
			headers: p['ws-opts.headers.Host'] ? { Host: p['ws-opts.headers.Host'] } : null };
	else if (p.network == 'grpc')
		transport = { type: 'grpc',
			service_name: p['grpc-opts.grpc-service-name'] || '' };
	else if (p.network == 'h2' || p.network == 'http')
		transport = { type: 'http', path: p['h2-opts.path'] || '/' };
	if (t == 'ss') {
		o.type = 'shadowsocks';
		o.method = p.cipher || 'aes-128-gcm';
		o.password = p.password || '';
		if (p.plugin) {
			o.plugin = (p.plugin == 'obfs') ? 'obfs-local' : p.plugin;
			let opts = [];
			for (let k in keys(p))
				if (index(k, 'plugin-opts.') == 0)
					push(opts, substr(k, 12) + '=' + p[k]);
			if (length(opts)) o.plugin_opts = join(';', opts);
		}
	} else if (t == 'vless') {
		o.type = 'vless'; o.uuid = p.uuid || '';
		if (p.flow) o.flow = p.flow;
		if (tls) o.tls = tls;
		if (transport) o.transport = transport;
	} else if (t == 'vmess') {
		o.type = 'vmess'; o.uuid = p.uuid || '';
		o.alter_id = int(p.alterId || 0);
		o.security = p.cipher || 'auto';
		if (tls) o.tls = tls;
		if (transport) o.transport = transport;
	} else if (t == 'trojan') {
		o.type = 'trojan'; o.password = p.password || '';
		o.tls = tls || { enabled: true, server_name: p.sni || server };
		if (transport) o.transport = transport;
	} else if (t == 'hysteria2') {
		o.type = 'hysteria2'; o.password = p.password || '';
		o.tls = tls || { enabled: true, server_name: p.sni || server };
		if (p.obfs) o.obfs = { type: p.obfs, password: p['obfs-password'] || '' };
	} else if (t == 'tuic') {
		o.type = 'tuic'; o.uuid = p.uuid || ''; o.password = p.password || '';
		o.tls = tls;
		if (p['congestion-controller']) o.congestion_control = p['congestion-controller'];
		if (p['udp-relay-mode']) o.udp_relay_mode = p['udp-relay-mode'];
	} else if (t == 'snell') {
		o.type = 'snell'; o.psk = p.psk || '';
		o.version = int(p.version || 4);
		if (p['obfs-opts.mode'])
			o.obfs_mode = p['obfs-opts.mode'];
		if (p['obfs-opts.host'])
			o.obfs_host = p['obfs-opts.host'];
	} else return null;
	return o;
}
function parse_clash_yaml(body) {
	let inline = match(body, /(^|\n)proxies:[ \t]*(\[.*\])[ \t]*(\n|$)/);
	if (inline) {
		let out = [], inner = substr(inline[2], 1, length(inline[2]) - 2);
		for (let part in split_top(inner, ',')) {
			let o = clash_to_outbound(parse_flow_map(trim(part)));
			if (o) push(out, o);
		}
		return out;
	}
	let lines = split(body, /\r?\n/), in_proxies = false, entries = [], cur = null;
	for (let line in lines) {
		if (match(line, /^proxies:[ \t]*$/)) { in_proxies = true; continue; }
		if (!in_proxies) continue;
		if (match(line, /^[A-Za-z][^:]*:/)) break;
		let m = match(line, /^[ \t]*-[ \t]+(.*)$/);
		if (m) {
			if (cur) push(entries, cur);
			let rest = trim(m[1]);
			cur = (substr(rest,0,1) == '{') ? parse_flow_map(rest) : {};
			if (substr(rest,0,1) != '{' && index(rest, ':') > 0) {
				let ci = index(rest, ':');
				cur[yaml_scalar(substr(rest,0,ci))] = yaml_scalar(substr(rest,ci+1));
			}
			cur._flow = (substr(rest,0,1) == '{');
			continue;
		}
		if (!cur || cur._flow) continue;
		m = match(line, /^[ \t]+([^:]+):[ \t]*(.*)$/);
		if (!m) continue;
		let indent = length(line) - length(replace(line, /^[ \t]+/, ''));
		let k = yaml_scalar(m[1]), v = trim(m[2]);
		if (v == '') { cur._parent = k; cur._parent_indent = indent; continue; }
		if (cur._parent && indent > (cur._parent_indent || 0)) k = cur._parent + '.' + k;
		else cur._parent = null;
		if (substr(v,0,1) == '{') {
			let sub = parse_flow_map(v);
			for (let sk in keys(sub)) cur[k + '.' + sk] = sub[sk];
		} else cur[k] = yaml_scalar(v);
	}
	if (cur) push(entries, cur);
	let out = [];
	for (let p in entries) {
		let o = clash_to_outbound(p);
		if (o) push(out, o);
	}
	return out;
}

export function parse_subscription(body) {
	body = body || '';
	if (substr(body, 0, 3) == chr(0xef) + chr(0xbb) + chr(0xbf))
		body = substr(body, 3);
	body = trim(body);
	if (!body) return [];
	if (substr(body, 0, 1) == '{' || substr(body, 0, 1) == '[') {
		try { return outbounds_from_json(json(body)); } catch (e) { return []; }
	}
	if (match(body, /(^|\n)proxies:[ \t]*(\n|\[)/))
		return parse_clash_yaml(body);
	let text = body;
	if (!match(body, /:\/\//)) {
		text = trim(b64d(body));
		// base64-wrapped sing-box JSON
		if (substr(text, 0, 1) == '{' || substr(text, 0, 1) == '[') {
			try { return outbounds_from_json(json(text)); } catch (e) { return []; }
		}
	}
	let out = [];
	for (let line in split(text, /\r?\n/)) {
		let o = parse_link(line);
		if (o) push(out, o);
	}
	return out;
}
