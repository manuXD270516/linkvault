## Context

El popup de la extensión (`apps/extension/src/popup/popup.ts`) es un script de DOM que se ejecuta al importarse: busca
los elementos con `mustEl` y llama a `void bootstrap()`. Toda operación pasa por `src/lib/bridge.ts` →
`runtime.sendMessage` → el listener de `src/background/service-worker.ts`. Ese listener siempre devuelve `true` y
responde con un `ExtensionMessageResult` (`lib/messaging.ts`), incluidos los errores de la API (`toFailure`). El
problema está entre el popup y el fondo: cuando el fondo no contesta, el popup no tiene camino. El diagnóstico está en
`proposal.md`.

Los tests de la extensión corren en Vitest con `environment: 'node'` (`apps/extension/vitest.config.mts`). Lo
testeado es lógica pura de `lib/`: `save-link.ts`, `refresh.ts`, `api.ts`. No hay jsdom.

## Goals / Non-Goals

**Goals:** que el popup nunca quede en blanco ni muestre el login por un fallo del fondo; un reintento corto y
acotado al abrir, más uno manual; un error visible en login, logout y guardar; tests de la normalización y de la
decisión.

**Non-Goals:** plazos para los mensajes que llaman a la API (Q2); cambiar el fondo, el manifiesto o la API; el
refresh (`extension-refresh-guard`, fila 43); diagnosticar *por qué* el fondo no responde.

## Decisions

### D1. El bridge nunca rechaza: normaliza a `background_unavailable`

`sendExtensionMessage` envuelve `getBrowser().runtime.sendMessage(message)` en `try/catch`. Primero valida el
resultado con un guardia puro `normalizeBackgroundResult(raw: unknown): ExtensionMessageResult`, exportado desde
`lib/messaging.ts`. Es válido:

- `{ ok: true, data? }`;
- `{ ok: false, error: { message: string, status?: number, code?: string } }`.

Cualquier otra cosa da `{ ok: false, error: { code: BACKGROUND_UNAVAILABLE, message: 'Background unavailable' } }`:
un rechazo, `undefined`, `null`, un `ok` que no es booleano, un `ok: false` sin `error.message` de tipo string, o una
excepción de `getBrowser()` (sin API WebExtension). `BACKGROUND_UNAVAILABLE = 'background_unavailable'` también se
exporta desde `messaging.ts`. En un fallo válido, un `status` que no es número o un `code` que no es string se
descarta y el resto pasa (H12).

El `message` es una constante. No se copia el error del navegador ni nada del mensaje enviado: un `LOGIN` lleva la
contraseña. El popup tampoco muestra nunca un `error.message`: solo pinta textos de `_locales`, elegidos por
`mapActionError` (D5, H13). Las funciones de alto nivel siguen igual hacia afuera: `saveLink` y `listGroups` lanzan
un `Error` con `code`, y `login`/`logout` devuelven el resultado. `getSession` se reimplementa sobre
`fetchSessionResult` en la tarea 1.2 y se borra al cablear el popup (D4, H1).

*Descartadas:* (a) lanzar un `BackgroundUnavailableError` tipado. Obliga a cada llamador a capturar, y lo que falta
hoy es justamente eso. (b) Normalizar en cada handler del popup. Repite la lógica y deja el bridge sin test.

### D2. Plazo por intento solo para `GET_SESSION`: 2000 ms

`GET_SESSION` solo lee `storage.local` en el fondo. Si un intento no contesta en 2000 ms, cuenta como
`background_unavailable`. El plazo es una carrera contra un `setTimeout` que se limpia cuando llega la respuesta. Se
testea con los timers falsos de Vitest: una respuesta a los 1999 ms gana y no deja timers pendientes; una a los
2100 ms pierde (H6).

Los mensajes que llaman a la API (`LOGIN`, `LOGOUT`, `SAVE_LINK`, `LIST_GROUPS`) **no** llevan plazo en este change.
`ExtensionApi` no aborta sus `fetch`: un plazo en el popup mostraría «error» con la operación todavía en curso, y
podría terminar bien después. Eso es Q2.

*Descartadas:* (a) sin plazo. Si el fondo despierta y no contesta, el arranque queda en «Un momento…» sin límite.
(b) El mismo plazo para todos los mensajes. Da errores falsos en un login o guardado lento.

### D3. Reintento automático corto, solo al arrancar y solo ante `background_unavailable`

El arranque hace hasta **3 intentos** de `GET_SESSION`, con esperas de **300 ms** y **700 ms** entre ellos
(`BOOTSTRAP_RETRY_DELAYS_MS = [300, 700]`). Reintenta solo si el resultado es `background_unavailable`. Un
`ok: true` corta enseguida. Peor caso, con los tres intentos agotando el plazo de D2: unos 7 s. Caso típico de fondo
ausente (rechazo inmediato): alrededor de 1 s.

El motivo es que un event page o un service worker suspendido puede tardar en registrar el listener. La simulación
del change archivado mostró que, sin listener, el rechazo es inmediato.

«Reintentar» ejecuta la **misma** secuencia acotada una vez por pulsación. El botón se deshabilita de forma
síncrona en el handler, antes del primer `await`. Además, la secuencia va envuelta en `createSingleFlight` de
`refresh.ts`, así que dos llamadas concurrentes (arranque y clic, o doble clic) comparten una sola secuencia: como
máximo 3 `GET_SESSION` (H4). No hay reintento automático después del último intento, ni temporizadores en segundo
plano, ni bucles.

`LOGIN`, `LOGOUT` y `SAVE_LINK` **no** se reintentan solos. El fondo pudo haberlos procesado aunque la respuesta se
perdiera. Además el login reenviaría la contraseña. Lo decide el usuario al ver el error.

La secuencia vive en `lib/popup-state.ts` como `loadBootState(fetchSession, policy)`, con `sleep` y `delaysMs`
inyectables (mismo patrón que `RefreshRetryPolicy` de `refresh.ts`).

*Descartadas:* (a) sin reintento automático. El usuario vería el error cada vez que abre el popup con el fondo
dormido. (b) Reintentar hasta tener respuesta. Es un bucle sin tope.

### D4. Tres estados de arranque; solo un `ok: true` con `null` es «sin sesión»

`resolveBootState(result: ExtensionMessageResult): BootState`, en `lib/popup-state.ts`:

| Resultado de `GET_SESSION` | Estado |
|---|---|
| `ok: true`, `data` objeto con `user` objeto | `{ kind: 'session', session }` |
| `ok: true`, `data` `null` o ausente | `{ kind: 'signed_out' }` |
| `ok: true` con otro `data` (malformado) | `{ kind: 'unavailable' }` |
| `ok: false` (cualquier código) | `{ kind: 'unavailable' }` |

Un `ok: false` en `GET_SESSION` es un fallo del fondo leyendo `storage.local`: la sesión no se pudo leer, no está
ausente. Mostrar el login en ese caso es lo que se corrige. `fetchSessionResult()` devuelve el
`ExtensionMessageResult` ya normalizado y la decisión queda en `resolveBootState`. `getSession()` vive sobre
`fetchSessionResult` mientras el popup lo use y se borra al cablearlo (H1). El guardia de forma mira `user`, no los
tokens: el popup no inspecciona tokens. Un `ok: true` con `data` malformado da `unavailable` sin reintentar (1
llamada; H12).

El estado `unavailable` muestra la vista nueva `#unavailable-view`: texto `backgroundUnavailable` y botón
`#retry-btn` (`retry`). Oculta login, guardado y «Cerrar sesión».

`applyI18n()` corre dentro del `try` del arranque. Si `getBrowser()` lanza ahí, el `catch` muestra `unavailable`
sin llamar a `t()`, con el texto ES por defecto del HTML (H11).

El indicador de carga se apaga en cuanto `GET_SESSION` resuelve y se muestra la vista. No espera a `LIST_GROUPS`:
el selector arranca con «Lista privada» y los grupos se agregan cuando llegan (H7).

### D5. Errores de las acciones: una función de mapeo, un resultado por vista

`mapActionError(action: 'login' | 'logout' | 'save', failure: { code?: string; status?: number }):
ActionErrorOutcome`, en `lib/popup-state.ts`, devuelve la clave de mensaje y qué vista mostrar:

| Acción | Fallo | Clave | Vista después |
|---|---|---|---|
| login | `background_unavailable` | `backgroundUnavailable` | login (con error) |
| login | otro `!ok` | `loginError` | login (con error) |
| save | `background_unavailable` | `backgroundUnavailable` | guardado (con error) |
| save | `status` 401 | `sessionExpired` | login |
| save | otro | `saveError` | guardado (con error) |
| logout | `background_unavailable` | `logoutError` | guardado (con error) |
| logout | otro `!ok` | — | login |

Fila de logout con otro `!ok`: `ExtensionApi.logout` borra la sesión en un `finally`. Si la API falla, el fondo
responde `!ok` con la sesión ya borrada, y el login es la vista correcta (es el comportamiento actual).
Con `background_unavailable`, el fondo no tocó nada y la sesión sigue en `storage.local`. Mostrar el login sería
mentir: al reabrir el popup volvería la sesión.

Reintentar un guardado que sí llegó al servidor devuelve `already_there` por la deduplicación de ADR-008, así que el
mensaje sigue siendo honesto.

En los tres handlers, `setLoading(false)` y la rehabilitación de «Guardar» quedan en `finally`. `#login-submit` se
deshabilita al enviar y se rehabilita en el `finally`; la contraseña no se vacía de más (H8). Ninguna promesa del
popup termina en `unhandledrejection`.

`LIST_GROUPS` conserva su degradación actual: si falla, el selector ofrece solo «Lista privada». Fuera de alcance:
es raro que el fondo conteste `GET_SESSION` y no conteste `LIST_GROUPS` un momento después.

### D6. La lógica se extrae a `lib/`; `popup.ts` no se testea con DOM

`popup.ts` se ejecuta al importarse y el proyecto no tiene jsdom. Testearlo pediría reestructurarlo y sumar una
dependencia. Lo que se decide va a `lib/popup-state.ts` (D3-D5) y a `lib/messaging.ts`/`bridge.ts` (D1-D2), con
tests en `node`. El cableado del DOM se verifica en la simulación (D8).

*Descartada:* jsdom + `popup.spec.ts`. Sale cara, y el riesgo que cubre (el cableado) ya lo cubre la simulación.

### D7. Paridad de claves ES/EN con un test

`src/lib/locales.spec.ts` lee `public/_locales/es/messages.json` y `en/messages.json` y exige el mismo conjunto de
claves, cada una con `message` no vacío. Hoy no hay ningún guardia de i18n para la extensión: `i18n-check` es solo del
SPA (ADR-050). Una clave nueva que falte en `en` haría que `t()` devuelva `''` y la vista de error quedaría sin
texto, que es otra forma de quedar en blanco.

### D8. Verificación manual con el arnés `sim/`, copiado

Se copia `openspec/changes/archive/2026-11-27-extension-firefox-background/sim/{server.mjs,stub.js,sim.html}` a
`openspec/changes/extension-popup-error/sim/`. La carpeta archivada no se toca.

`sim.html` duplica el `<body>` de `popup.html`, así que se actualiza con la vista nueva. El stub agrega un parámetro
`bg`:

- `bg=none`: no carga el fondo. Reemplaza a `?manifest=old`, que pedía un `manifest-old.json` que no quedó en el
  archivo. El alias se mantiene solo si cabe en una línea (B6).
- `bg=late`: el listener se registra 600 ms después de cargar el popup (fondo que despierta).
- `bg=undefined`: el listener contesta sin llamar a `sendResponse`.
- `bg=hang`: el listener devuelve `true` y no responde nunca. Agota el plazo de D2 en los 3 intentos, unos 7 s (H5).
- `seed=session`: el stub arranca con una sesión ficticia en su `storage.local`, con tokens falsos que no sirven contra
  la API. La sesión persiste en `sessionStorage` entre recargas de la página (H3).
- `window.__simDropBackground()`: quita los listeners en caliente (el fondo cae con el popup abierto).

Las capturas van a `sim/` del change. El arnés sigue siendo de verificación; no entra en `apps/**`.

## Risks / Trade-offs

- **Respuesta perdida tras procesar** (el fondo cae entre el `fetch` y `sendResponse`). El popup muestra
  `backgroundUnavailable` aunque el login o el guardado se hayan hecho. Mitigación: el guardado es idempotente
  (`already_there`), y reabrir el popup tras un login perdido muestra la sesión. Riesgo aceptado.
- **Arranque lento en frío de un event page de Firefox** (módulos ES). Puede pasar el plazo de 2000 ms en el primer
  intento; los dos reintentos lo absorben. Si en Firefox real se ve el error con el fondo sano, se suben los valores
  (son constantes con test).
- **La simulación no es Firefox ni Chromium real.** El stub imita los modos de fallo, pero el navegador interno no
  carga extensiones unpacked. La prueba con Chrome unpacked (parando el service worker) y con Firefox real queda como
  verificación manual del owner (tarea 3.3, diferida), y no condiciona la fusión (H14).
- **`getSession()` se borra.** Solo la usa `popup.ts`. Convive con `fetchSessionResult` hasta el cableado (H1).
- **Logout con la respuesta perdida (H9).** Si el fondo borró la sesión y la respuesta no llega, el popup muestra «No se
  pudo cerrar la sesión» con la sesión ya cerrada. El siguiente «Guardar» da 401 y lleva al login; reabrir el popup
  también lo corrige. Riesgo aceptado.
- **`GET_SESSION` con `ok: false` persistente (H10).** Si `storage.local.get` falla siempre, el usuario queda en
  `unavailable`, sin «Cerrar sesión», y «Reintentar» no cambia nada. Es raro, porque `readSession` normaliza la forma.
  Riesgo aceptado.
- **Guardado hecho y respuesta perdida (B3)** y **peor caso de unos 7 s de espera (B4):** ver el primer riesgo y D3.

## Open Questions

- **Q1 [bloqueante para `/opsx:apply`] ¿Se aplica antes de cerrar la fila 35?** Según ADR-048 y ADR-051, ningún
  change de otra fila entra antes de cerrar la fila 35 sin una excepción del owner.
  - (a) Excepción de la misma clase que ADR-055 §1 (solo la extensión, sin despliegue ni `platform/*`): aplicar y
    fusionar ya.
  - (b) Esperar a cerrar 35c.

  **Recomendación: (a).** Es la misma clase que la fila 44, que el owner aprobó el 2026-11-27. Completa ese arreglo
  (el fallo que dejó a la vista la simulación) y son unas 11 tareas acotadas a `apps/extension`. Ninguna medición de
  35b depende de él.

  Respuesta del owner (2026-11-30): (a). Literal: «Aprobado, Q1 a, Q2 a, Q3 a, avancemos».
- **Q2 [no bloqueante] ¿Plazo para los mensajes que llaman a la API?**
  - (a) No en este change. Si hace falta, se agrega después con `AbortSignal` en `ExtensionApi`, para que el plazo
    corte la operación de verdad.
  - (b) Plazo de 30 s en el popup, con un texto «No se pudo confirmar; revisa en LinkVault».

  **Recomendación: (a).** Un plazo que no aborta el `fetch` da errores falsos, y el `fetch` del navegador ya tiene
  su propio límite.

  Respuesta del owner (2026-11-30): (a).
- **Candidato futuro, junto con Q2 (B5):** un login que falla porque la API está caída (el fondo responde `!ok`)
  sigue mostrando «Revisa el correo y la contraseña». Queda fuera de alcance de este change.
- **Q3 [no bloqueante] ¿La simulación condiciona la fusión?**
  - (a) Sí: el PR no se fusiona sin la tarea 3.2 hecha y con capturas.
  - (b) No: alcanzan los tests de `lib/`.

  **Recomendación: (a).** El cableado del DOM (D6) solo se prueba ahí.

  Respuesta del owner (2026-11-30): (a).

## Debate ronda 1

Cerrado el 2026-11-29 con `critic` P0 = 0 y `business` V0 = 0. La sesión principal decidió como `reflect`. Donde la
tabla resume el hallazgo, el detalle está en la transcripción del debate.

| Id | Decisión | Motivo / dónde quedó |
|---|---|---|
| H1 | Aceptado | La 1.2 agrega `fetchSessionResult` y reimplementa `getSession` sobre él; se borra en la 2.3 (cableado). Orden 1.1 → 1.2 → 2.1 → 2.2 → 2.3, con cada commit en verde (D1, D4, tasks) |
| H2 | Aceptado | Paso de la 3.2: manifiesto normal, sin sesión, `__simDropBackground()`, «Entrar» → error del fondo, no `loginError` |
| H3 | Aceptado | Stub con `?seed=session` (sesión ficticia, tokens falsos) y persistencia en `sessionStorage` (D8, 3.1) |
| H4 | Aceptado, opción (b) | Arranque y «Reintentar» envueltos en `createSingleFlight` y testeados (dos llamadas concurrentes → como máximo 3 `GET_SESSION`); `disabled` síncrono en el cableado; doble clic en la simulación (D3, 2.1, 2.3, 3.2) |
| H5 | Aceptado | Modos `bg=undefined` y `bg=hang`; paso de unos 7 s que termina en la vista de error (D8, 3.2) |
| H6 | Aceptado | Casos de 1999 ms (gana la respuesta, sin timers pendientes) y de 2100 ms (pierde), con timers falsos; se quita «inyectable» (D2, 1.2) |
| H7 | Aceptado | El indicador se apaga al resolver `GET_SESSION` y mostrar la vista, sin esperar a `LIST_GROUPS` (D4, spec) |
| H8 | Aceptado | `#login-submit` deshabilitado hasta el `finally`, sin vaciar la contraseña de más (D5, 2.3) |
| H9 | Aceptado como riesgo documentado | Si el fondo borró la sesión en `LOGOUT` y la respuesta se pierde, el popup muestra «No se pudo cerrar la sesión» con la sesión ya cerrada. El siguiente «Guardar» da 401 → `sessionExpired` → login. Se corrige solo al primer guardado o al reabrir. Sin código (Risks) |
| H10 | Aceptado como riesgo documentado | Si `GET_SESSION` devuelve `ok: false` de forma persistente (`storage.local.get` falla siempre), el usuario queda en la vista `unavailable`, sin «Cerrar sesión», y «Reintentar» da siempre lo mismo. Es raro, porque `readSession` normaliza la forma. Sin código (Risks) |
| H11 | Aceptado | `applyI18n()` y `t()` llaman a `getBrowser()` fuera del `try` del arranque; si falta la API, el `catch` que usa `t()` volvería a lanzar. `applyI18n` pasa dentro del `try`, y el `catch` muestra la vista sin `t()`, con el texto ES por defecto del HTML (D4, 2.3) |
| H12 | Aceptado | Se descartan `status`/`code` de tipo inválido; test de `ok: true` con `data` malformado → `unavailable` con 1 llamada (D1, D4, 1.1, 2.1) |
| H13 | Aceptado | El popup muestra solo textos de `_locales`, nunca `error.message` (D1, spec) |
| H14 | Diferido | El navegador interno no carga extensiones unpacked. Queda como verificación manual del owner (Chrome unpacked tras parar el SW, y Firefox real), sin condicionar la fusión (tarea 3.3) |
| B1 + B2 | Aceptados | Texto de `backgroundUnavailable`: ES «La extensión no responde. Reintenta en unos segundos; si sigue igual, reinicia el navegador o guarda el enlace desde la web de LinkVault.» / EN «The extension is not responding. Try again in a few seconds; if it keeps failing, restart the browser or save the link from the LinkVault website.» (spec, 2.2, 3.2) |
| B3 | Sin cambios | Si el fondo cae después de procesar un guardado, se ve «no responde» aunque el link quedó guardado; reintentar da `already_there` (ADR-008, idempotente). El texto de B1 ya invita a reintentar (Risks) |
| B4 | Sin cambios | Peor caso de unos 7 s en «Un momento…» (3 × 2000 ms), típico de 1 s. Las constantes tienen test y se ajustan si Firefox real lo pide (D3, Risks) |
| B6 | Sin cambios | El alias `?manifest=old` se quita si cuesta más de una línea (D8, 3.1) |
| B7 | Rechazado | Mostrar o copiar la URL de la pestaña en la vista de error es alcance de más; el texto de B1 ya da la salida |
| B9 | Sin cambios | Los textos de `retry` («Reintentar»/«Try again») y `logoutError` («No se pudo cerrar la sesión. Inténtalo de nuevo.»/«Could not sign out. Try again.») son claros y usan el mismo tuteo |
| B5 | Fuera de alcance | Un login que falla porque la API está caída (el fondo responde `!ok`) sigue diciendo «Revisa el correo y la contraseña». Candidato futuro, junto con Q2 |
| B8 / Q1 | Para el owner | Q1 sigue bloqueante para `/opsx:apply` |
