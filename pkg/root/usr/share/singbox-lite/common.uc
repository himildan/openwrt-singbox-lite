// singbox-lite common helpers
import { readfile, writefile, stat, mkdir, popen, open } from 'fs';
import { cursor } from 'uci';

export const CONF = 'singbox-lite';
export const RUN_DIR = '/var/run/singbox-lite';
export const DEFAULT_CONFIG_DIR = '/etc/singbox-lite';
// Kept for compatibility; prefer config_dir()/nodes_file().
export const DATA_DIR = DEFAULT_CONFIG_DIR;
export const NODES_FILE = DATA_DIR + '/nodes.json';
export const LEGACY_NODES_FILE = RUN_DIR + '/nodes.json';
export const CONFIG_FILE = RUN_DIR + '/config.json';
export const LOG_FILE = '/var/log/singbox-lite.log';
export const CORE_LOG_FILE = '/var/log/singbox-lite-core.log';

export function uci() {
	// load() first: without it add() returns null and writes vanish
	let u = cursor();
	u.load(CONF);
	return u;
}

export function get_main(u) {
	let m = {};
	u.foreach(CONF, 'main', s => { m = s; });
	return m;
}

export function sections(u, type) {
	let out = [];
	u.foreach(CONF, type, s => push(out, s));
	return out;
}

// Fixed config directory (custom path removed in v0.5.4; data
// backup/restore covers portability instead).
export function config_dir() {
	return DEFAULT_CONFIG_DIR;
}

export function nodes_file() {
	return config_dir() + '/nodes.json';
}

// Append-only (LOG_FILE is on tmpfs /var/log); the full read+rewrite
// truncation only runs once the file passes 64 KiB, keeping the last
// 200 lines, instead of on every log call.
export function log_disabled() {
	try {
		let u = cursor(), dis = false;
		u.foreach(CONF, 'main', s => { dis = (s.log_disabled == '1'); });
		return dis;
	} catch (e) { return false; }
}

export function log(msg) {
	if (log_disabled()) return;
	let t = localtime(time());
	let line = sprintf('[%04d-%02d-%02d %02d:%02d:%02d] %s\n', t.year, t.mon, t.mday, t.hour, t.min, t.sec, msg);
	let f = open(LOG_FILE, 'a');
	if (f) { f.write(line); f.close(); }
	let st = stat(LOG_FILE);
	if (st && st.size > 65536) {
		let lines = split(readfile(LOG_FILE) || '', '\n');
		if (length(lines) > 200) lines = slice(lines, length(lines) - 200);
		writefile(LOG_FILE, join('\n', lines));
	}
}

function shell_quote(s) {
	return "'" + replace('' + s, /'/g, "'\\''") + "'";
}

export function ensure_dirs() {
	mkdir(RUN_DIR, 0755);
	let dir = config_dir();
	// mkdir -p via shell: the configured path may be nested
	let p = popen('mkdir -p ' + shell_quote(dir) +
		' && chmod 700 ' + shell_quote(dir) + ' 2>/dev/null');
	p.close();
}

export function chmod600(path) {
	let p = popen('chmod 600 ' + shell_quote(path) + ' 2>/dev/null');
	p.close();
}

export function b64decode(s) {
	// ucode has no base64 decode; use coreutils via popen in caller when needed
	return s;
}

export function urldecode(s) {
	if (!s) return '';
	return replace(replace(s, /\+/g, ' '), /%([0-9a-fA-F]{2})/g, (m, h) => chr(int('0x' + h)));
}

export function parse_query(qs) {
	let out = {};
	if (!qs) return out;
	for (let pair in split(qs, '&')) {
		let kv = split(pair, '=', 2);
		if (kv[0]) out[urldecode(kv[0])] = urldecode(kv[1] || '');
	}
	return out;
}
