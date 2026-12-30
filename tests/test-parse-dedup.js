// Local mirror test for parse_subscription + dedup (ucode logic in
// pkg/root/usr/share/singbox-lite/{parse,main}.uc). Builds a fake
// sing-box JSON subscription: 24 vless nodes, same uuid, different
// server/path/SNI, emoji tags. Asserts all 24 survive dedup.
// Real-code check on router: ucode main.uc parse-test < fake.json
'use strict';
const fs = require('fs');
const outbounds = [
  { type: 'selector', tag: 'proxy', outbounds: ['auto'] },
  { type: 'urltest', tag: 'auto', outbounds: [] },
  { type: 'direct', tag: 'direct' },
];
for (let i = 1; i <= 24; i++) {
  outbounds.push({
    type: 'vless',
    tag: '🌏 节点-' + i,
    server: 'node' + i + '.example.com',
    server_port: 443,
    uuid: '11111111-2222-3333-4444-555555555555',
    tls: { enabled: true, server_name: 'sni' + i + '.example.com' },
    transport: { type: 'ws', path: '/path-' + i, headers: { Host: 'host' + i + '.example.com' } },
  });
}
// one exact duplicate must be dropped
outbounds.push(JSON.parse(JSON.stringify(outbounds[3])));
const body = JSON.stringify({ outbounds });
fs.writeFileSync(__dirname + '/fake-subscription.json', body);

const SKIP = { direct: 1, block: 1, selector: 1, urltest: 1, dns: 1 };
function canon(v) {
  if (Array.isArray(v)) return '[' + v.map(canon).join(',') + ']';
  if (v && typeof v === 'object')
    return '{' + Object.keys(v).sort().map(k => JSON.stringify(k) + ':' + canon(v[k])).join(',') + '}';
  return JSON.stringify(v);
}
const parsed = JSON.parse(body).outbounds
  .filter(o => o.type && !SKIP[o.type])
  .map(o => (o._name = o.tag || o.server, o));
const seen = new Set(), kept = [];
for (const n of parsed) {
  const o = { ...n }; delete o._source; delete o.tag;
  const key = canon(o);
  if (seen.has(key)) continue;
  seen.add(key); kept.push(n);
}
console.log('parsed:', parsed.length, 'after dedup:', kept.length);
if (kept.length !== 24) { console.error('FAIL: expected 24'); process.exit(1); }
console.log('PASS: 24/24 retained, exact duplicate dropped');
