// Stub de la API WebExtension para simular el popup con el fondo (event page) en una página.
// Modos por query: bg=none (sin fondo), bg=late (listeners a los 600 ms), bg=undefined (contesta sin sendResponse),
// bg=hang (devuelve true y nunca responde), seed=session (sesión ficticia), tab=<url> (URL de la pestaña).
// storage.local persiste en sessionStorage; __simBreakAccess() reemplaza el access token por uno inválido.
(() => {
  window.__simLog = [];
  const q = new URLSearchParams(location.search);
  const bgMode = q.get('bg');
  if (q.get('tab')) window.__simTabUrl = q.get('tab');
  const listeners = [];
  const log = (...a) => { (window.__simLog ||= []).push(a.map(String).join(' ')); };
  const STORE_KEY = '__simStore';
  let store = {};
  try { store = JSON.parse(sessionStorage.getItem(STORE_KEY) || '{}'); } catch { store = {}; }
  const persist = () => { try { sessionStorage.setItem(STORE_KEY, JSON.stringify(store)); } catch {} };
  if (q.get('seed') === 'session') {
    // Tokens ficticios que la API rechazaría; usuario de prueba.
    Object.assign(store, {
      lv_ext_access_token: 'sim-access-not-a-token',
      lv_ext_refresh_token: 'sim-refresh-not-a-token',
      lv_ext_access_expires_at: Date.now() + 10 * 60 * 1000,
      lv_ext_user: { id: 'sim-user', email: 'sim@example.invalid', displayName: 'Usuario simulado' },
    });
    persist();
    log('seed=session');
  }
  let messages = {};
  const browser = {
    runtime: {
      onMessage: { addListener: (fn) => {
        if (bgMode === 'late') { setTimeout(() => { listeners.push(fn); log('onMessage.addListener (late)'); }, 600); return; }
        listeners.push(fn); log('onMessage.addListener');
      } },
      sendMessage: (msg) => new Promise((resolve, reject) => {
        log('sendMessage', msg && msg.type);
        if (listeners.length === 0) { reject(new Error('Could not establish connection. Receiving end does not exist.')); return; }
        if (bgMode === 'hang') { return; }
        if (bgMode === 'undefined') { resolve(undefined); return; }
        let answered = false;
        for (const fn of listeners) {
          const keep = fn(msg, { id: 'sim' }, (r) => { answered = true; resolve(r); });
          if (keep !== true && !answered) resolve(undefined);
        }
      }),
      getURL: (p) => new URL(p, location.href).href,
      id: 'linkvault@linkvault.app',
    },
    storage: { local: {
      get: async (keys) => { const out = {}; for (const k of [].concat(keys ?? Object.keys(store))) if (k in store) out[k] = store[k]; return out; },
      set: async (obj) => { Object.assign(store, obj); persist(); log('storage.set', Object.keys(obj).join(',')); },
      remove: async (keys) => { for (const k of [].concat(keys)) delete store[k]; persist(); log('storage.remove', [].concat(keys).join(',')); },
    } },
    i18n: {
      getMessage: (key, subs) => { const m = messages[key]; if (!m) return ''; let t = m.message; [].concat(subs ?? []).forEach((s, i) => { t = t.replace('$' + (i + 1), s); }); return t; },
      getUILanguage: () => 'es',
    },
    tabs: { query: async () => [{ id: 1, url: window.__simTabUrl || 'https://empleos.example.invalid/ofertas/sim-1', title: 'Oferta simulada' }] },
  };
  window.browser = browser; window.chrome = browser;
  window.__simStore = store;
  window.__simDropBackground = () => { listeners.length = 0; log('fondo caído (listeners vaciados)'); };
  window.__simBreakAccess = () => { store.lv_ext_access_token = 'sim-invalid-access'; persist(); log('access token invalidado'); };
  window.__simReset = () => { try { sessionStorage.removeItem(STORE_KEY); } catch {} };
  window.__simLoadMessages = async () => { messages = await (await fetch('_locales/es/messages.json')).json(); };
  window.addEventListener('error', (e) => log('ERROR', e.message));
  window.addEventListener('unhandledrejection', (e) => log('UNHANDLED', e.reason && e.reason.message));
})();
