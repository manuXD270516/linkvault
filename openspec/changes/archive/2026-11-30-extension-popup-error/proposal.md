## Why

Es un hallazgo de la simulación del 2026-11-27 del change archivado `extension-firefox-background` (tarea 2.2 de
`openspec/changes/archive/2026-11-27-extension-firefox-background/tasks.md`, captura
`sim/03-manifiesto-anterior-popup-vacio.jpg`). Con el manifiesto anterior el fondo no arranca y el popup queda **en
blanco**: sin mensaje y sin forma de reintentar.

El defecto no es solo de Firefox. El código de `main` (8784ee8a) lo muestra así:

- El popup (`apps/extension/src/popup/popup.ts`) no habla con la API: todo pasa por `src/lib/bridge.ts` →
  `runtime.sendMessage` hacia el fondo (`src/background/service-worker.ts`).
- `sendExtensionMessage` devuelve sin validar lo que resuelva `sendMessage`. Si el fondo no responde,
  `sendMessage` **rechaza** («Receiving end does not exist», «message port closed…») o **resuelve `undefined`** (un
  listener que no llama a `sendResponse`). Pasa cuando el fondo no cargó, cuando el service worker o el event page
  está suspendido o despertando, o cuando el contexto se cierra a mitad de la respuesta.
- Si `sendMessage` rechaza, `bootstrap()` también rechaza: el `finally` apaga el «Un momento…», pero no se muestra
  ninguna vista (las dos empiezan con `hidden`). Si resuelve `undefined`, `getSession()` cae con `TypeError` al leer
  `result.ok`, con el mismo resultado.
- Si el fondo responde `!ok`, `getSession()` lo convierte en `null` y el popup muestra el **login** aunque haya una
  sesión guardada. Reloguear no arregla nada si el problema es el fondo.
- `onLogin`, `onLogout` y `onSave` no capturan el rechazo. `onLogout` ni mira el resultado: con el fondo caído no
  cambia nada visible y la sesión sigue en `storage.local`. `onLogin` deja «Guardar» deshabilitado. `onSave`
  muestra el «No se pudo guardar» genérico. El rechazo queda como `unhandledrejection`.

Sin fondo la extensión no puede hacer nada. Lo que falta es que el popup **lo diga** y deje reintentar, en lugar de
quedar en blanco o mentir con un login.

## What Changes

- **Bridge que no rechaza:** `sendExtensionMessage` convierte el rechazo de `sendMessage`, la respuesta ausente y la
  malformada en `{ ok: false, error: { code: 'background_unavailable', message } }`. El código es una constante
  exportada desde `lib/messaging.ts`. El `message` es fijo, no copia el mensaje enviado (que en `LOGIN` lleva la
  contraseña) ni el error del navegador. `GET_SESSION` lleva además un plazo por intento, porque solo lee
  `storage.local` (D2).
- **Decisión pura en `lib/`:** un módulo nuevo `apps/extension/src/lib/popup-state.ts` concentra la decisión del
  arranque (sesión / sin sesión / fondo no disponible), el reintento acotado y el texto de error de cada acción. El
  popup queda como cableado del DOM. Se testea con Vitest en entorno `node`, igual que `save-link.ts` y `refresh.ts`.
- **Arranque con reintento corto y estado de error:** si el fondo no responde, el arranque reintenta `GET_SESSION`
  dos veces (300 ms y 700 ms, tres intentos en total). Si sigue sin respuesta, muestra una vista «La extensión no
  responde. Reintenta en unos segundos; si sigue igual, reinicia el navegador o guarda el enlace desde la web de
  LinkVault.» con un botón «Reintentar». El botón repite el mismo arranque acotado, en vuelo único (single-flight).
  Nada reintenta solo después de eso. El indicador de carga se apaga al mostrar la vista, sin esperar a los grupos.
- **Acciones sin fondo:** login, logout y guardar muestran un error en su vista, siempre con textos de `_locales` y
  nunca con el `error.message` crudo. Con el fondo caído, el logout **no** muestra el login (la sesión sigue
  guardada). El indicador de carga se apaga siempre, y «Entrar» y «Guardar» vuelven a su estado.
- **i18n:** claves nuevas `backgroundUnavailable`, `retry` y `logoutError` en `apps/extension/public/_locales/es` y
  `en`, más un test que exige el mismo juego de claves en los dos idiomas.
- **Verificación manual:** reutiliza el arnés `sim/` del change archivado, copiado a la carpeta de este change, con
  modos para fondo ausente, fondo que despierta tarde, respuesta vacía, fondo colgado, sesión sembrada y fondo que
  deja de responder. Lleva capturas. La prueba con Chrome unpacked y con Firefox real queda para el owner y no
  condiciona la fusión.

**Fuera de alcance:** cambios de API y de manifiesto; `extension-refresh-guard` (aparcada, fila 43: refresh, Web
Locks); plazos para los mensajes que llaman a la API (`LOGIN`, `LOGOUT`, `SAVE_LINK`, `LIST_GROUPS`; Q2);
publicar en AMO o Chrome Web Store; tocar la carpeta archivada de `extension-firefox-background`.

## Precedencia (fila 35)

Solo la extensión: sin despliegue, sin `platform/*`, sin API ni datos. 35b deja la extensión fuera del alcance de
los invitados, así que este change no altera la precedencia 35a→35b→35c ni la medición de 35b. Queda como
candidata fuera de `openspec-changes.yaml`, como la fila 37. Aplicarlo antes de cerrar la fila 35 necesita la
excepción del owner, de la misma clase que ADR-055 §1 (Q1 del `design.md`). Precedente: fila 44, aprobada el
2026-11-27.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `extension/save-link`: tres requirements nuevos sobre cómo se comporta el popup cuando el fondo no responde
  (mensajería normalizada, arranque con estado de error y reintento, acciones con error visible). Los requirements
  existentes no cambian.

## Impact

- **Código:** `apps/extension/src/lib/bridge.ts`, `src/lib/messaging.ts`, `src/lib/popup-state.ts` (nuevo) y sus
  specs (`bridge.spec.ts`, `popup-state.spec.ts`, `locales.spec.ts`), `src/popup/popup.ts`, `popup.html`,
  `src/popup/popup.css` (si hace falta) y `public/_locales/{es,en}/messages.json`. Sin cambios en
  `src/background/`, `manifest.template.json`, `build/` ni la API.
- **Docs:** `docs/design-v0.2.md` §6 fila **45**.
- **Datos, dependencias, despliegue y CI:** ninguno. Los tests nuevos entran por `extension:test`.
- **Agentes:** `frontend-dev` (etiqueta `[frontend]`). La simulación manual la corre el agente en el navegador interno
  y la revisa el owner.
