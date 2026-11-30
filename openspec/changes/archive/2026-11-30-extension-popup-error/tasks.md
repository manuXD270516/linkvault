## 0. Antes de aplicar

Cada tarea cabe en menos de una hora. En las de código, el test va **primero** y se lo ve fallar contra el código sin
arreglar; ese fallo se anota en el «Estado» de la tarea. Los guardias llevan su falsación: se rompe a propósito lo que
vigilan, se ve el rojo y se restaura. Las decisiones D1-D8 y el debate están en `design.md`.

El orden es 1.1 → 1.2 → 2.1 → 2.2 → 2.3, con cada commit en verde (`extension:lint`, `typecheck` y `test`). Por eso
`getSession` sigue vivo hasta la 2.3 (H1).

- [x] 0.1 [infra] La Q1 del `design.md` tiene respuesta del owner, anotada con fecha debajo de la Q1 en una línea
  que empieza por «Respuesta del owner (AAAA-MM-DD):». Lo mismo con la Q2 y la Q3 si el owner las contesta. Si Q1 =
  (b), el change se detiene acá hasta que se archive la 35c. Verificar: `grep -c "Respuesta del owner (20"
  openspec/changes/extension-popup-error/design.md` devuelve al menos `1` (antes, `0`).

## 1. Puente normalizado

- [x] 1.1 [frontend] **Guardia de forma del resultado (D1).** Primero crear `apps/extension/src/lib/messaging.spec.ts`
  con estos casos:
  - «normalizeBackgroundResult passes a valid ok result through»;
  - «normalizeBackgroundResult passes a valid failure with status and code through»;
  - «normalizeBackgroundResult drops a non numeric status and a non string code» (H12);
  - «normalizeBackgroundResult maps undefined and null to background_unavailable»;
  - «normalizeBackgroundResult maps a non boolean ok to background_unavailable»;
  - «normalizeBackgroundResult maps a failure without a string error message to background_unavailable».

  El spec cae al importar, porque `normalizeBackgroundResult` y `BACKGROUND_UNAVAILABLE` no existen. Después, en
  `apps/extension/src/lib/messaging.ts`, exportar `BACKGROUND_UNAVAILABLE = 'background_unavailable'` y
  `normalizeBackgroundResult(raw: unknown): ExtensionMessageResult`, sin `any` y con estrechamiento por `typeof`.
  Verificar: `pnpm nx run extension:test --skip-nx-cache` verde con los 6 casos, y `extension:typecheck` y
  `extension:lint` verdes. Falsación: aceptar cualquier objeto con `ok === false` sin mirar `error.message` hace caer
  el sexto caso; copiar `status` sin mirar su tipo hace caer el tercero. Restaurar.

- [x] 1.2 [frontend] **`sendExtensionMessage` no rechaza; plazo de `GET_SESSION` (D1, D2).** Primero crear
  `apps/extension/src/lib/bridge.spec.ts`, con un `chrome` falso en `globalThis` (tipado con `unknown` + cast a
  `ExtBrowser`, sin `any`) que se restaura en `afterEach`. Usar `vi.useFakeTimers()` en todo el archivo. Casos:
  - «sendExtensionMessage maps a rejected sendMessage to background_unavailable»;
  - «sendExtensionMessage maps an undefined response to background_unavailable»;
  - «sendExtensionMessage maps a missing WebExtension API to background_unavailable»;
  - «sendExtensionMessage keeps a valid background failure unchanged»;
  - «sendExtensionMessage never copies the sent message or the browser error into the failure». Hace un `LOGIN`
    con la contraseña `s3cret-sim`, el rechazo lleva ese texto en su `message`, y se comprueba que
    `JSON.stringify(result)` no contiene `s3cret-sim`;
  - «fetchSessionResult returns the background answer at 1999 ms and leaves no pending timers» (respuesta a los
    1999 ms; después, `vi.getTimerCount()` es `0`);
  - «fetchSessionResult resolves background_unavailable when the answer arrives at 2100 ms»;
  - «getSession keeps returning the session or null on top of fetchSessionResult».

  Los casos del 1 al 3 y del 6 al 8 caen sobre el código actual (rechazo propagado, `undefined` devuelto o función
  inexistente). Anotar el fallo. Después, en `bridge.ts`:
  - `sendExtensionMessage` con `try/catch` y `normalizeBackgroundResult`;
  - `fetchSessionResult()`, que devuelve el `ExtensionMessageResult` normalizado con el plazo de
    `SESSION_TIMEOUT_MS = 2000`. Usa `setTimeout` y lo limpia cuando llega la respuesta; no recibe el temporizador por
    parámetro;
  - `getSession()` se reimplementa sobre `fetchSessionResult` con su comportamiento actual, para que `popup.ts`
    compile sin cambios. Se borra en la 2.3.

  Verificar: `extension:test --skip-nx-cache`, `extension:typecheck` y `extension:lint` verdes. Falsación: quitar el
  `catch` hace caer el primer caso; devolver el `error.message` del rechazo hace caer el quinto; no limpiar el
  `setTimeout` hace caer el sexto. Restaurar.

## 2. Decisión del popup

- [x] 2.1 [frontend] **`lib/popup-state.ts` (D3-D5).** Primero crear `apps/extension/src/lib/popup-state.spec.ts`
  con estos casos:
  - «resolveBootState returns session for ok with a user object»;
  - «resolveBootState returns signed_out only for ok with null data»;
  - «resolveBootState returns unavailable for ok false with any code»;
  - «loadBootState returns unavailable after a single call for ok with malformed data» (H12);
  - «loadBootState retries background_unavailable with 300 and 700 ms and stops after 3 attempts». Con un `sleep`
    falso que registra las esperas, se comprueba `[300, 700]` y 3 llamadas;
  - «loadBootState stops at the first ok result» (el tercer intento devuelve sesión: 3 llamadas, estado `session`);
  - «loadBootState does not retry a non background_unavailable failure» (1 llamada);
  - «createBootLoader shares one sequence between concurrent calls». Dos llamadas sin esperar dan como máximo 3
    `GET_SESSION` y el mismo estado (H4);
  - «mapActionError maps background_unavailable on logout to logoutError and keeps the save view»;
  - «mapActionError maps other logout failures to the login view»;
  - «mapActionError maps login failures to backgroundUnavailable or loginError by code»;
  - «mapActionError maps save 401 to sessionExpired with the login view and other failures to saveError»;
  - «mapActionError only returns locale keys and never the failure message» (H13).

  El spec cae al importar. Después, implementar:
  - `BootState` y `resolveBootState`;
  - `BOOTSTRAP_RETRY_DELAYS_MS = [300, 700]`;
  - `loadBootState(fetchSession, policy?)`;
  - `createBootLoader(fetchSession, policy?)`, que envuelve `loadBootState` en `createSingleFlight` de `refresh.ts`;
  - `mapActionError`, según las tablas de D4 y D5.

  Sin DOM ni `getBrowser()`. Verificar: `extension:test --skip-nx-cache`, `extension:typecheck` y `extension:lint`
  verdes. Falsación: devolver `signed_out` ante `ok: false` hace caer el tercer caso; cambiar el tope a 4 intentos hace
  caer el quinto; quitar el `createSingleFlight` hace caer el octavo. Restaurar.

- [x] 2.2 [frontend] **Textos ES/EN y guardia de paridad (D7, B1 + B2).** Primero crear
  `apps/extension/src/lib/locales.spec.ts` con «es and en locales define the same keys with non empty messages». Lee
  los dos `messages.json` con `readFileSync` desde `import.meta.dirname`. Si el `include` del `tsconfig.spec.json` o
  de Vitest no lo alcanza, ajustarlo. Después, agregar `backgroundUnavailable`, `retry` y `logoutError` primero solo a
  `es`: el test cae, y ese fallo se anota. Luego agregarlos a `en`:
  - `backgroundUnavailable`: ES «La extensión no responde. Reintenta en unos segundos; si sigue igual, reinicia el
    navegador o guarda el enlace desde la web de LinkVault.» / EN «The extension is not responding. Try again in a few
    seconds; if it keeps failing, restart the browser or save the link from the LinkVault website.»;
  - `retry`: ES «Reintentar» / EN «Try again»;
  - `logoutError`: ES «No se pudo cerrar la sesión. Inténtalo de nuevo.» / EN «Could not sign out. Try again.».

  Cada clave lleva su `description`. Las claves todavía no se usan, y ninguna regla de lint las rechaza por eso.
  Verificar: `extension:test --skip-nx-cache` verde. Falsación: borrar `retry` de `en` hace caer el test. Restaurar.

- [x] 2.3 [frontend] **Cablear el popup (D3-D5).** En `apps/extension/popup.html`, agregar
  `<section id="unavailable-view" class="panel hidden" role="alert">` con un `<p data-i18n="backgroundUnavailable">`
  y un `<button type="button" id="retry-btn" class="primary" data-i18n="retry">`, con textos ES por defecto.

  En `src/popup/popup.ts`:
  - un único `createBootLoader(fetchSessionResult)` para el arranque y para «Reintentar», más una función
    `showBootState(state)` que muestra exactamente una de las tres vistas;
  - el indicador de carga se apaga después de `showBootState`, y `fillGroups` corre sin `await` en ese camino, con
    su propio manejo de errores (H7);
  - `#retry-btn` se deshabilita de forma síncrona, antes del primer `await`, y se rehabilita en el `finally` (H4);
  - `onLogin`, `onLogout` y `onSave` usan `mapActionError`, envuelven la llamada en `try/catch/finally` y dejan en el
    `finally` `setLoading(false)`, la rehabilitación de «Guardar» y la de `#login-submit`, que se deshabilita al
    enviar (H8);
  - `onLogout` pasa a mirar el resultado y, con `background_unavailable`, muestra `logoutError` en `#save-error`;
  - ningún `textContent` recibe un `error.message`: solo `t(clave)` (H13);
  - `applyI18n()` pasa dentro del `try` de `bootstrap()`, que captura cualquier excepción restante y muestra
    `unavailable` **sin** llamar a `t()`, con el texto ES por defecto del HTML (H11);
  - se borra `getSession` de `bridge.ts` y su caso de `bridge.spec.ts`.

  Sin `console.log`. Sin loguear el correo ni la contraseña. Verificar: `extension:typecheck`, `extension:lint`,
  `extension:test`, `extension:build` y `extension:build-firefox` verdes; `grep -rn "getSession" apps/extension/src`
  sin resultados; `grep -n "error.message\|\.message" apps/extension/src/popup/popup.ts` sin asignaciones al DOM.

## 3. Verificación manual (simulación)

- [x] 3.1 [infra] **Arnés copiado y con modos de fallo (D8).** Copiar `server.mjs`, `stub.js` y `sim.html` de
  `openspec/changes/archive/2026-11-27-extension-firefox-background/sim/` a
  `openspec/changes/extension-popup-error/sim/`. La carpeta archivada no se toca: `git status` no la muestra.
  Cambios:
  - actualizar el `<body>` de `sim.html` con el de `popup.html` de la 2.3;
  - en `sim.html`, leer `bg` de la query: `none` no carga `background.scripts`. `?manifest=old` queda como alias solo
    si cabe en una línea; si no, se quita (B6);
  - en `stub.js`:
    - `bg=late` retrasa 600 ms el registro de listeners del fondo;
    - `bg=undefined` hace que el listener conteste sin `sendResponse`;
    - `bg=hang` hace que el listener devuelva `true` y no responda nunca (H5);
    - `window.__simDropBackground()` vacía los listeners;
  - en `stub.js`, `seed=session` siembra en `storage.local` una sesión ficticia: `user` de prueba y tokens falsos que
    la API rechazaría. El `storage.local` del stub persiste en `sessionStorage` entre recargas (H3). Ningún token real
    entra al arnés;
  - comentar el uso en la cabecera de `server.mjs`.

  Verificar: con `node openspec/changes/extension-popup-error/sim/server.mjs dist/apps/extension-firefox
  openspec/changes/extension-popup-error/sim` (build de Firefox apuntando al proxy, como en la fila 44),
  `http://localhost:4310/?bg=none` carga la página y `window.__simLog` registra `sin background.scripts`. Si el
  servidor se arranca, se apaga al terminar.

  Estado (2026-11-30): arnés copiado a `sim/` (la carpeta archivada no cambia). `sim.html` lleva el `<body>` de la 2.3 y
  lee `bg`; `?manifest=old` quedó como alias en la misma línea que `bg=none`. `stub.js` suma `bg=late`, `bg=undefined`,
  `bg=hang`, `__simDropBackground()`, `seed=session` (tokens ficticios) y `storage.local` persistido en
  `sessionStorage` (`__simReset()` lo vacía). Con `?bg=none`, `__simLog` registra `sin background.scripts`.

- [x] 3.2 [infra] **Recorrido con capturas** en el navegador interno, contra la pila e2e local (`:3100`). Guardar
  las capturas en `openspec/changes/extension-popup-error/sim/`:
  1. `?bg=none`: después de 1 s, más o menos, aparece la vista «La extensión no responde…» con «Reintentar», sin
     login y sin «Un momento…» (`01-fondo-ausente.jpg`). Pulsar «Reintentar»: `__simLog` muestra exactamente 3
     `sendMessage GET_SESSION` más y vuelve la misma vista. Un doble clic rápido en «Reintentar» también suma como
     máximo 3 (H4);
  2. `?bg=late&seed=session`: vista de guardado sin pasar por el error (`02-fondo-despierta.jpg`);
  3. `?bg=undefined`: estado de error, no login (`03-respuesta-vacia.jpg`);
  4. `?bg=hang`: «Un momento…» durante unos 7 s y después la vista de error (`04-fondo-colgado.jpg`; H5);
  5. manifiesto normal, iniciar sesión con una cuenta local de prueba y después `__simDropBackground()`:
     - «Guardar» muestra el error y el botón sigue habilitado (`05-guardar-sin-fondo.jpg`);
     - «Cerrar sesión» muestra «No se pudo cerrar la sesión» y sigue en la vista de guardado
       (`06-logout-sin-fondo.jpg`);
  6. manifiesto normal y sin sesión: `__simDropBackground()` y después «Entrar». Muestra el error del fondo, no
     «Revisa el correo y la contraseña», y «Entrar» vuelve a estar habilitado (`07-login-sin-fondo.jpg`; H2).

  En ningún paso aparece `UNHANDLED` en `__simLog`. Anotar en el «Estado» la fecha y el resultado de cada paso, sin
  tokens, contraseñas ni correos reales. Según la Q3, condiciona la fusión.

  Estado (2026-11-30), navegador interno del desktop, build de Firefox con `EXTENSION_API_BASE_URL=http://localhost:4310`
  y pila e2e aislada (`:3100`); cuenta local de prueba creada para la ocasión y credenciales borradas al terminar:
  1. OK: 3 `GET_SESSION`, vista de error sin login ni «Un momento…». «Reintentar» pulsado dos veces seguidas: botón
     deshabilitado al instante, exactamente 3 `GET_SESSION` más, misma vista y botón habilitado al final.
  2. OK: el fondo registra el listener a los 600 ms, tercer intento con éxito y vista de guardado sin pasar por el error.
  3. OK: 3 intentos con respuesta vacía, vista de error.
  4. OK: a los 3 s «Un momento…» sigue visible y ninguna vista; a los 9 s, vista de error y el indicador apagado.
  5. OK: login real, `__simDropBackground()`; «Guardar» muestra el error y queda habilitado; «Cerrar sesión» muestra
     «No se pudo cerrar la sesión. Inténtalo de nuevo.» y sigue en la vista de guardado.
  6. OK: sin sesión, `__simDropBackground()` y «Entrar»: botón deshabilitado durante el envío, error del fondo en lugar
     de «Revisa el correo y la contraseña» y botón habilitado al final.
  Camino feliz sin regresión: con el fondo vivo, «Guardar» da «Guardado en LinkVault» y «Cerrar sesión» vuelve al login.
  Ningún paso registró `UNHANDLED` ni `ERROR` en `__simLog`. Capturas `01`-`07` en esta carpeta.

- [ ] 3.3 [infra] **Diferida al owner: prueba en navegadores reales** (H14). El navegador interno no carga
  extensiones unpacked. No condiciona la fusión:
  - Chrome: cargar `dist/apps/extension` como unpacked, detener el service worker desde
    `chrome://extensions` y abrir el popup. Debe arrancar bien, porque el mensaje despierta al SW;
  - Firefox real: el recorrido de la tarea 2.2 de la fila 44.

  Anotar en el «Estado» la versión del navegador, la fecha y el resultado, sin credenciales. Si se archiva sin hacer,
  queda marcada como diferida en el archivo, igual que la 4.1 de la fila 42.

## 4. Cierre

- [x] 4.1 [infra] **Fila 45 al día.** En `docs/design-v0.2.md` §6, la fila 45 pasa de «candidata» a «Estado
  (AAAA-MM-DD): archivado» con el PR cuando se fusione, como las filas 42 y 44. Verificar: `grep -n "^| 45 |"
  docs/design-v0.2.md` muestra el estado nuevo.

- [x] 4.2 [frontend] `pnpm nx affected -t lint,typecheck,test,i18n-check --base=origin/main` verde.
  `node node_modules/@fission-ai/openspec/bin/openspec.js validate extension-popup-error --strict --no-interactive`
  y `validate --all --strict --no-interactive` verdes. `bash infra/ci/repo-checks.sh` verde. Verificar: las cuatro
  salidas en el «Estado».

  Estado 4.1 (2026-11-30): fila 45 en «archivado»; el número de PR se enlaza en un commit aparte, como en las filas 42 y 44.
  Estado 4.2 (2026-11-30): `nx affected -t lint,typecheck,test,i18n-check --base=origin/main` verde (4 tareas);
  `validate extension-popup-error --strict`: válido; `validate --all --strict`: 82 passed, 0 failed; `repo-checks`: ok,
  5 comprobaciones. 3.3 queda diferida al owner (no condiciona la fusión).
