#!/bin/bash
# Установка сервера для сайта «Китайский с Дианой». Запускать от root на Ubuntu 24.04.
set -e
export DEBIAN_FRONTEND=noninteractive
IP=$(curl -s4 https://api.ipify.org || hostname -I | awk '{print $1}')
HOST="${1:-$(echo $IP | tr . -).sslip.io}"
echo "Адрес сервера будет: https://$HOST"
apt-get update -y
apt-get install -y nodejs caddy curl
mkdir -p /opt/kitayskiy/data
cat > /opt/kitayskiy/server.js <<'JSEOF'
// Сервер для сайта «Китайский с Дианой»: заменяет Supabase (две команды: cd_get и cd_put).
// Без внешних пакетов. Нужен Node.js 18+.
const http = require('http'), fs = require('fs'), path = require('path');
const DIR = process.env.DATA_DIR || path.join(__dirname, 'data');
const PORT = +process.env.PORT || 8080;
const FILE = path.join(DIR, 'state.json');
fs.mkdirSync(path.join(DIR, 'backups'), { recursive: true });

let state = null; // {data, rev}
function load() {
  if (fs.existsSync(FILE)) { state = JSON.parse(fs.readFileSync(FILE, 'utf8')); return; }
  state = { rev: 1, data: {
    payInfo: 'Оплата переводом. Реквизиты Диана присылает в мессенджер.',
    users: [{ id: 'u0', role: 'admin', nick: 'Диана', login: 'diana', pass: 'смени-меня-' + Math.random().toString(36).slice(2, 10) }],
    lessons: [], prog: {}, progx: {}, disney: {}, results: [], tp: [],
    prices: [{ m: 40, p: 600 }, { m: 45, p: 650 }] } };
  persist();
  console.log('Создана пустая база. Логин админа: diana, пароль:', state.data.users[0].pass);
}
function persist() {
  const tmp = FILE + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(state));
  fs.renameSync(tmp, FILE);
  const day = new Date().toISOString().slice(0, 10);
  const bk = path.join(DIR, 'backups', 'state-' + day + '.json');
  if (!fs.existsSync(bk)) {
    fs.copyFileSync(FILE, bk);
    const all = fs.readdirSync(path.join(DIR, 'backups')).sort();
    all.slice(0, Math.max(0, all.length - 60)).forEach(f => fs.unlinkSync(path.join(DIR, 'backups', f)));
  }
}
load();

const sleep = ms => new Promise(r => setTimeout(r, ms));
const same = (a, b) => String(a || '').trim().toLowerCase() === String(b || '').trim().toLowerCase();
const findUser = (d, login, pass) => (d.users || []).find(x => same(x.login, login) && x.pass === pass);

function studentView(d, u) {
  const uid = u.id, tariff = u.tariff || '';
  const best = new Map(); // для каждой длительности: тариф ученика важнее общего
  (d.prices || []).forEach(x => {
    const t = x.t || '';
    if (t !== tariff && t !== '') return;
    const m = +x.m, ismain = t === '';
    if (!best.has(m) || (best.get(m).ismain && !ismain)) best.set(m, { m, p: +x.p, ismain });
  });
  const prices = [...best.values()].sort((a, b) => a.m - b.m).map(({ m, p }) => ({ m, p }));
  const { tariff: _t, ...uu } = u;
  const v = {
    payInfo: d.payInfo, prices, theme: d.theme, users: [uu],
    lessons: (d.lessons || []).filter(l => l.sid === uid),
    prog: d.prog && d.prog[uid] !== undefined ? { [uid]: d.prog[uid] } : {},
    progx: Object.fromEntries(Object.entries(d.progx || {}).filter(([k]) => k.startsWith(uid + ':'))),
    disney: d.disney && d.disney[uid] !== undefined ? { [uid]: d.disney[uid] } : {},
    results: [], tp: []
  };
  Object.keys(v).forEach(k => { if (v[k] === undefined || v[k] === null) delete v[k]; });
  return v;
}

async function cdGet({ p_login, p_pass }) {
  const d = state.data, u = findUser(d, p_login, p_pass);
  if (!u) { await sleep(600); return { ok: false }; }
  return { ok: true, uid: u.id, role: u.role, rev: state.rev, db: u.role === 'admin' ? d : studentView(d, u) };
}
async function cdPut({ p_login, p_pass, p_db, p_rev }) {
  const d = state.data;
  const adm = (d.users || []).find(x => x.role === 'admin' && same(x.login, p_login) && x.pass === p_pass);
  if (!adm) { await sleep(600); return { ok: false, err: 'auth' }; }
  if (+p_rev !== state.rev) return { conflict: true, rev: state.rev, db: d };
  if (!p_db || !(p_db.users || []).some(x => x.role === 'admin')) return { ok: false, err: 'noadmin' };
  state = { rev: state.rev + 1, data: p_db };
  persist();
  return { ok: true, rev: state.rev };
}

const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'apikey, content-type, authorization, x-client-info', 'Access-Control-Allow-Methods': 'POST, GET, OPTIONS', 'Access-Control-Max-Age': '86400' };
let busy = Promise.resolve();
http.createServer((req, res) => {
  const send = (code, obj) => { res.writeHead(code, { ...CORS, 'Content-Type': 'application/json; charset=utf-8' }); res.end(JSON.stringify(obj)); };
  if (req.method === 'OPTIONS') { res.writeHead(204, CORS); return res.end(); }
  const url = req.url.split('?')[0];
  if (req.method === 'POST' && url === '/import') {
    const tf = path.join(DIR, 'import.token');
    const tok = new URL(req.url, 'http://x').searchParams.get('token');
    if (!fs.existsSync(tf) || !tok || tok !== fs.readFileSync(tf, 'utf8').trim()) return send(403, { error: 'no' });
    let b = ''; req.setEncoding('utf8'); req.on('data', c => b += c);
    return req.on('end', () => {
      try {
        const d = JSON.parse(b);
        if (!d || !Array.isArray(d.users) || !d.users.some(x => x.role === 'admin')) return send(400, { error: 'в файле нет админа' });
        state = { rev: state.rev + 1, data: d }; persist(); fs.unlinkSync(tf);
        send(200, { ok: true, users: d.users.length });
      } catch (e) { send(400, { error: 'bad json' }); }
    });
  }
  if (req.method === 'GET' && (url === '/health' || url === '/rest/v1/')) return send(200, { ok: true });
  const m = url.match(/^\/rest\/v1\/rpc\/(cd_get|cd_put)$/);
  if (req.method !== 'POST' || !m) return send(404, { error: 'not found' });
  let body = '', size = 0; req.setEncoding('utf8');
  req.on('data', c => { size += c.length; if (size > 30e6) { send(413, { error: 'too big' }); req.destroy(); } else body += c; });
  req.on('end', () => {
    let args; try { args = JSON.parse(body || '{}'); } catch (e) { return send(400, { error: 'bad json' }); }
    busy = busy.then(async () => {
      try { send(200, m[1] === 'cd_get' ? await cdGet(args) : await cdPut(args)); }
      catch (e) { console.error(e); send(500, { error: 'server' }); }
    });
  });
}).listen(PORT, () => console.log('Слушаю порт', PORT));
JSEOF
[ -f /opt/kitayskiy/data/import.token ] || (head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' > /opt/kitayskiy/data/import.token)
cat > /etc/systemd/system/kitayskiy.service <<'SVC'
[Unit]
Description=Kitayskiy s Dianoy API
After=network.target
[Service]
ExecStart=/usr/bin/node /opt/kitayskiy/server.js
Environment=PORT=8080
Environment=DATA_DIR=/opt/kitayskiy/data
Restart=always
User=root
[Install]
WantedBy=multi-user.target
SVC
cat > /etc/caddy/Caddyfile <<CADDY
$HOST {
  reverse_proxy 127.0.0.1:8080
}
CADDY
systemctl daemon-reload
systemctl enable kitayskiy
systemctl restart kitayskiy
systemctl restart caddy
sleep 5
echo
echo "================ ГОТОВО ================"
echo "Адрес сервера: https://$HOST"
echo "Код для переноса данных: $(cat /opt/kitayskiy/data/import.token)"
echo "Проверка: открой https://$HOST/health , должно быть {\"ok\":true}"
