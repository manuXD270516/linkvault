// Uso: node openspec/changes/extension-api-errors/sim/server.mjs dist/apps/extension-firefox openspec/changes/extension-api-errors/sim
// Modos (query de sim.html): bg=none | bg=late | bg=undefined | bg=hang, seed=session; en consola: __simDropBackground().
// Sirve el build de Firefox + la página de simulación en :4310 y hace proxy de /api a la API de la pila e2e (:3100).
// Modo del proxy /api (fila 46): GET /__sim/api?mode=ok|down|hang&status=<n>&delay=<ms>&path=<prefijo>&once=1
//   mode=down destruye el socket; mode=hang no responde nunca; status=<n> responde ese estado con { code, message }
//   (503 → internal_error; 429 → too_many_attempts con Retry-After: 900); delay=<ms> reenvía enseguida y retrasa solo
//   la respuesta (si el cliente aborta, la petición a la API sigue); path=<prefijo> limita el modo a esas rutas;
//   once=1 lo aplica a la próxima petición que coincida y vuelve a ok. Sin parámetros, responde el modo vigente.
import http from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join } from 'node:path';
const [,, distDir, simDir] = process.argv;
const types = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.png': 'image/png', '.svg': 'image/svg+xml' };
const OK = { mode: 'ok', status: 0, delay: 0, path: '', once: false };
let sim = { ...OK };
const bodies = { 503: { code: 'internal_error', message: 'Service unavailable' }, 429: { code: 'too_many_attempts', message: 'Too many attempts' } };

function proxy(req, res, delay) {
  const up = http.request({ host: '127.0.0.1', port: 3100, path: req.url, method: req.method, headers: { ...req.headers, host: 'localhost:3100' } }, (r) => {
    const chunks = [];
    r.on('data', (c) => chunks.push(c));
    r.on('end', () => {
      const send = () => { if (res.destroyed) return; res.writeHead(r.statusCode, r.headers); res.end(Buffer.concat(chunks)); };
      if (delay > 0) setTimeout(send, delay); else send();
    });
  });
  up.on('error', (e) => { if (!res.destroyed) { res.writeHead(502); res.end(String(e)); } });
  req.pipe(up);
}

http.createServer(async (req, res) => {
  if (req.url.startsWith('/__sim/api')) {
    const q = new URL(req.url, 'http://x').searchParams;
    if ([...q.keys()].length > 0) {
      sim = { mode: q.get('mode') || 'ok', status: Number(q.get('status') || 0), delay: Number(q.get('delay') || 0), path: q.get('path') || '', once: q.get('once') === '1' };
    }
    res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(sim)); return;
  }
  if (req.url.startsWith('/api/')) {
    const active = req.method !== 'OPTIONS' && (!sim.path || req.url.startsWith(sim.path));
    const cur = active ? sim : OK;
    if (active && sim.once) sim = { ...OK };
    if (cur.mode === 'down') { req.socket.destroy(); return; }
    if (cur.mode === 'hang') { req.resume(); return; }
    if (cur.status) {
      req.resume();
      const headers = { 'content-type': 'application/json' };
      if (cur.status === 429) headers['retry-after'] = '900';
      res.writeHead(cur.status, headers);
      res.end(JSON.stringify(bodies[cur.status] || { code: 'internal_error', message: 'Simulated' })); return;
    }
    proxy(req, res, cur.delay); return;
  }
  const path = decodeURIComponent(req.url.split('?')[0]).split('/').filter((x) => x && x !== '..').join('/');
  for (const base of [simDir, distDir]) {
    try { const body = await readFile(join(base, path || 'sim.html')); res.writeHead(200, { 'content-type': types[extname(path)] || 'application/octet-stream' }); res.end(body); return; } catch {}
  }
  res.writeHead(404); res.end('not found');
}).listen(4310, '127.0.0.1', () => console.log('sim on http://localhost:4310'));
