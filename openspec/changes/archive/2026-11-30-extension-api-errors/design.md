## Context

La extensión habla con la API solo desde el fondo (`src/background/service-worker.ts`). El popup envía un mensaje
(`src/lib/bridge.ts`), el fondo llama a `ExtensionApi` (`src/lib/api.ts`) y responde con un `ExtensionMessageResult`
(`src/lib/messaging.ts`). La fila 45 dejó resuelto el tramo popup ↔ fondo: el bridge nunca rechaza, `GET_SESSION`
tiene plazo de 2000 ms y `mapActionError` (`src/lib/popup-state.ts`) elige textos de `_locales`.

Este change trata el tramo fondo ↔ API, que hoy tiene dos huecos (detalle en `proposal.md`):

1. **Sin plazo.** `requestJson` llama a `fetch` sin `signal`. Una API que acepta la conexión y no contesta deja la
   operación colgada lo que decida el navegador, con el refresh single-flight (`createSingleFlight` en
   `src/lib/refresh.ts`) reteniendo el mutex mientras tanto.
2. **Sin clasificación.** Un `fetch` que rechaza llega al popup como `{ message }` sin `code`. El popup no distingue
   la red caída de un `5xx`, un `429` o unas credenciales inválidas, y en el login muestra `loginError` para todo.

Restricciones: sin cambios de API ni de manifiesto. Tests de la extensión en Vitest con `environment: 'node'`, sin
jsdom (D6 de la fila 45). El popup solo muestra textos de `_locales`, nunca un `error.message`.

Lo que responde la API, verificado en el código de la rama (`apps/api/src/presentation/http/api-error.ts`,
`modules/auth/domain/errors.ts` y `modules/links/presentation/links.controller.ts`):

| Caso | Respuesta |
|---|---|
| Correo o contraseña incorrectos (`extension/login`) | `401` `invalid_credentials` |
| Cuerpo inválido (correo mal formado) | `400` `validation_error` |
| Límite de intentos del login (ADR-020 §5, compartido por ADR-038 §4) | `429` `too_many_attempts` y `Retry-After` |
| Falta `X-Requested-With` | `403` `csrf_header_missing` |
| Refresh inválido, caducado o reusado | `401` `invalid_refresh` |
| Refresh rotado hace < 10 s con el sucesor usado | `409` `refresh_conflict` (ADR-072) |
| `POST /api/links` | Hoy sin límite propio; `POST /api/links/import` sí responde `429` `too_many_attempts` |
| Error interno | `500` `internal_error`; un proxy delante puede dar `502`/`503`/`504` sin cuerpo JSON |

## Goals / Non-Goals

**Goals:** que toda llamada a la API termine en un plazo conocido y abortando el `fetch`; que el fallo llegue al popup
con un `code` o un `status` que permita elegir un texto honesto; que el login culpe a las credenciales solo cuando la
API las rechaza; que un guardado sin confirmar invite a reintentar sin miedo a duplicar; que el plazo no trabe el
mutex del refresh, no descarte un token rotado que sí llegó y no cueste la sesión por presentar después un token ya
rotado.

**Non-Goals:** cambiar la API, el manifiesto o el arranque del popup (fila 45); reintentos automáticos de `LOGIN`,
`LOGOUT` o `SAVE_LINK`; una cola local de guardados pendientes; el compare-and-set de la sesión en `storage.local`
(`extension-refresh-guard`, fila 43, aparcada); mostrar el tiempo de `Retry-After` (Q4); diagnosticar *por qué* la
API no responde.

## Decisions

### D1. Plazo por operación de 15000 ms dentro de `ExtensionApi`

`API_OPERATION_TIMEOUT_MS = 15_000`, exportada desde `src/lib/api.ts`. Cada método público que llama a la API
(`login`, `logout`, `listGroups`, `saveLink` y `refresh`) abre **un** plazo al empezar y lo cierra en un `finally`.
El plazo cubre la operación entera: en `saveLink`, la primera petición, la espera del refresh que dispare un `401` y
el reintento comparten los mismos 15000 ms. El usuario espera, como mucho, un plazo por pulsación.

El plazo es un módulo puro nuevo, `src/lib/deadline.ts`:

- `createDeadline(ms): Deadline`, con `signal` (de un `AbortController`), `expired(): boolean` y `dispose()`. Usa
  `setTimeout` y `dispose()` lo limpia. No usa `AbortSignal.timeout`: los timers falsos de Vitest no lo controlan, y
  los casos de 14999 y 15000 ms tienen que ser exactos.
- `waitWithin(promise, deadline)`: espera `promise` o rechaza con `ApiTransportError('timeout')` cuando vence el
  plazo, y quita el listener de `abort` al resolverse. Si el `signal` ya está abortado al llamarla, rechaza enseguida
  sin registrar nada (H9). Sirve para esperar algo que el plazo no debe abortar (D4).

`requestJson` recibe el `signal` y lo pasa en `init.signal` al `fetch`. El plazo también cubre la lectura del cuerpo
(`response.json()`, y la de `toError`), porque el `signal` del `fetch` corta el cuerpo en curso.

**Por qué 15000 ms:**

- **Cota inferior.** Lo normal es menos de 1-2 s: el login es Argon2id más el límite de intentos en Redis, que falla
  abierto a los 200 ms (ADR-020 §5); el guardado es una escritura en Mongo más el outbox, y el enriquecimiento corre
  aparte en el worker. 15 s deja margen de un orden de magnitud para una API que arranca en frío o una red lenta, sin
  dar errores falsos.
- **Cota superior.** Pasados unos 15 s, quien mira «Un momento…» ya no espera un resultado. Además, el fondo de un
  MV3 de Chromium se detiene tras unos 30 s sin eventos, y conviene que la operación termine bien antes. Si el
  navegador detiene el fondo antes, el popup recibe `background_unavailable`, que la fila 45 ya trata.
- **Precedente.** El SPA corta la restauración inicial a los 10 s (ADR-020 §3). Aquí se usa más porque hay escrituras
  (login, guardado): un plazo corto deja más respuestas perdidas tras una escritura hecha.

El valor es una constante con test. Si la simulación o el uso real piden otro, se cambia ahí (Q2). El refresh tiene
sus propios plazos (D4).

*Descartadas:* (a) un plazo por petición en lugar de por operación. Un `saveLink` con refresh podría tardar 3 × 15 s.
(b) Temporizador en el popup. Ya lo descartó la fila 45: no corta el `fetch` y da errores falsos. (c)
`AbortSignal.timeout`. No se puede testear con exactitud.

### D2. Fallos de transporte con `code` estable y sin `status`

Error nuevo `ApiTransportError` en `src/lib/transport-error.ts` (lo re-exporta `api.ts`; vive aparte para que
`deadline.ts` lo use sin un import circular). Su constructor recibe **solo** el `code` (`'timeout' |
'network_error'`) y fija el `message` (`'Request timed out'` / `'Network error'`). No guarda el error original ni
lo pasa como `cause`, que podría llevar la URL o el texto del navegador (H8). Los códigos son constantes exportadas
desde `lib/messaging.ts`, junto a `BACKGROUND_UNAVAILABLE`: `API_TIMEOUT = 'timeout'` y `API_NETWORK_ERROR =
'network_error'`.

Un fallo es **de transporte** solo si trae uno de esos códigos **y no trae `status`**. Si la API respondiera algún día
un `code` `timeout` con un estado HTTP, se trata por su `status` (H7).

La clasificación mira **el plazo propio**. Chromium y Firefox rechazan un `fetch` abortado con `AbortError` y un
fallo de red con `TypeError` (H6), así que el nombre del error también serviría. Pero el plazo propio es la única
fuente de verdad sobre *quién* abortó, y no depende de que el error conserve su nombre al cruzar capas.

| Dónde falla | Plazo vencido | Resultado |
|---|---|---|
| `fetch` rechaza | sí | `ApiTransportError('timeout')` |
| `fetch` rechaza | no | `ApiTransportError('network_error')` |
| lectura del cuerpo de un `2xx` rechaza | sí | `ApiTransportError('timeout')` |
| lectura del cuerpo de un `2xx` rechaza | no | el error tal cual (fallo genérico, sin `code`) |
| respuesta HTTP con error | — | `ApiHttpError(status, code)`, como hoy |
| `401` y el plazo ya vencido antes del refresh o del reintento | sí | `ApiTransportError('timeout')`, sin llamar al refresh |

Un `5xx` o un `429` siguen siendo `ApiHttpError`. El popup decide por `status` (D5). El `message` de un
`ApiTransportError` nunca copia la URL, el error del navegador ni nada de la petición, que en el login lleva la
contraseña.

Ni el fondo ni `ExtensionApi` reintentan por su cuenta un `login`, un `logout` o un `saveLink` que falla por plazo o
por red. El fondo pudo procesarlos, y el login reenviaría la contraseña. Lo decide el usuario al ver el texto. El
único reintento automático es el del refresh (D4), que no reenvía credenciales ni escribe datos del usuario.

*Descartadas:* (a) Clasificar solo por `error.name`. Funciona en los dos navegadores, pero no distingue el plazo
propio de otro abort. (b) Un solo código `api_unreachable` para red y plazo. El guardado necesita distinguir «no
salió» de «no se confirmó» (D5).

### D3. `toFailure` sale del service worker a `lib/message-failure.ts`

El service worker registra su listener al importarse y no se testea en `node`. La conversión pasa a una función pura
`toMessageFailure(error: unknown): ExtensionMessageResult` en `src/lib/message-failure.ts`:

- `ApiHttpError` → `{ status, code, message }`, como hoy;
- `ApiTransportError` → `{ code, message }` fijo, **sin** `status`;
- `SessionReplacedError` (D4, R8; vive en `transport-error.ts`) → `{ code: "session_replaced", message }` fijo, sin `status`;
- cualquier otro error → `{ message: 'Unknown error' }`. Ya no copia el `message` del error: puede traer detalles
  internos y el popup no lo usa.

El service worker solo cambia el import y la llamada. `normalizeBackgroundResult` no cambia: ya deja pasar un `code`
string y un `status` numérico, y descarta los de tipo inválido (H12 de la fila 45). Un test lo fija para los dos
códigos nuevos.

### D4. Refresh con plazo propio, reintento inmediato, fin duro y época de sesión

El refresh es compartido (`createSingleFlight`, ADR-072 y requirement «Refresh single-flight»). Por eso su plazo no
puede ser el de quien lo espera. Si un `saveLink` que vence abortara el refresh compartido, abortaría también la
espera de otra operación, y podría tirar una rotación que el servidor ya confirmó.

- **Plazo propio por intento: 5000 ms (H1, R3).** `REFRESH_ATTEMPT_TIMEOUT_MS = 5_000`. Cada intento abre su propio
  plazo y aborta su `fetch` al vencer. Nunca recibe el `signal` de quien lo espera.
- **Un intento vencido se reintenta una vez, enseguida (H1).** Si el servidor rotó el token y la respuesta no llegó a
  tiempo, la extensión se queda con el token anterior. Presentarlo pasados 10 s es reuso: la API revoca la sesión y
  deja un aviso de reuso falso (ADR-020 §3, ADR-072). Presentarlo dentro de los 10 s desde la rotación devuelve un
  hermano (ADR-072 §1) o, si no hubo rotación, una rotación normal. Los 10 s se miden **en el servidor**, desde que
  rota, y el cliente no lo ve. Lo que el cliente garantiza es enviar el reintento inmediatamente, a más tardar a los
  5000 ms del intento anterior: con un plazo de 5 s, el reintento llega a tiempo salvo que el tránsito de ida del
  reintento más el retraso del primero superen los 5 s restantes (R3, Risks).
- **Contadores separados (R4).** `refreshWithRetries` gana la opción `isTimeout`. Lleva un contador para el único
  reintento por `timeout` (inmediato, sin espera ni jitter) y otro para los `409`, que siguen con su política
  (250/500/1000 ms y tope de 3). Un `timeout` no consume un hueco de los `409`, y viceversa: un vuelo puede tener un
  `timeout`, tres `409` y un éxito. Un segundo `timeout` sale con `timeout`, sin borrar la sesión.
- **Fin duro a los 25000 ms (H11, R2).** `REFRESH_FLIGHT_TIMEOUT_MS = 25_000`, con un `AbortController` por vuelo. Al
  vencer el tope, el vuelo aborta el intento en curso y rechaza con `timeout`. El `AbortController` del vuelo aborta con
  un motivo, `'cap'` o `'epoch'`, y el rechazo se traduce por ese motivo antes de `isConflict`/`isTimeout`: `cap` →
  `timeout` sin reintento, `epoch` → `session_replaced` (S3). El plazo de cada intento escucha el `abort` del vuelo y
  lo reenvía a su propio `AbortController`; `dispose()` quita ese listener. No se usa `AbortSignal.any`: Firefox lo
  tiene desde la 124 y el piso de la extensión es la 121 (`strict_min_version`, ADR-047; S2). Ese abort **no** es un `timeout`
  reintentable. `refreshWithRetries` mira `flight.expired()` antes de cada intento y después de cada `sleep` de `409`,
  y sale sin enviar nada más. Después del tope no se escribe nada en `storage.local`. Sin esto, el abort del tope
  disparaba el reintento inmediato, el `sleep` no era abortable y, como `waitWithin` suelta a quien espera, el bucle
  seguía con el mutex ya liberado. Peor caso documentado: 25 s con el mutex tomado. Ninguna operación espera más que
  su propio plazo de 15 s.
- **Quien espera, deja de esperar.** `authorizedJson` y el `refresh()` público esperan el refresh compartido con
  `waitWithin(this.runRefresh(), deadline)`. Si vence el plazo de la operación, esa operación falla con `timeout` y
  el refresh sigue.
- **Apertura síncrona (S4).** La época del vuelo y su `AbortController` se fijan de forma síncrona al abrir el vuelo,
  antes de cualquier `await`. Un logout que llega mientras el vuelo lee el token lo encuentra ya registrado, lo
  aborta, y el vuelo no envía nada.
- **Un solo token por vuelo (R1).** El vuelo lee el refresh token **una vez**, al empezar, y lo reutiliza en cada
  intento. Un reintento nunca vuelve a leer `readSession()`, así que nunca manda el token de otra cuenta.
- **Época de sesión y abort del vuelo (H2, R1, R7).** `ExtensionApi` lleva un contador `sessionEpoch` en memoria y
  guarda la época con que empezó cada vuelo.
  - `logout` sube la época **al empezar**.
  - `login` la sube **solo después de un `POST` con éxito**, justo antes de `writeSession`. Un login que falla no
    toca la sesión ni el vuelo (R7).
  - Al subir la época, `login` y `logout` **abortan el vuelo en curso**, con el mismo `AbortController` del tope.
    Nunca hay dos refresh en vuelo, como pide el requirement y ADR-072 (§Consecuencias: la extensión serializa con su
    mutex).
  - Un vuelo abortado o terminado con otra época rechaza con un código propio, `session_replaced`
    (`SESSION_REPLACED`, exportado desde `messaging.ts`, sin `status`; R8). No escribe la sesión.
  - `onRetriesExhausted` (`409` agotado) y el `clearSession()` ante `401` comprueban la época: un vuelo viejo nunca
    borra la sesión nueva (R1).
  - **Comparar y escribir en el mismo tick (R10).** La comparación de la época y la llamada a `writeSession` (o a
    `clearSession`) van seguidas, sin ningún `await` en medio. Así, un `login` o `logout` no puede colarse entre las
    dos. `chrome.storage.local` aplica las operaciones en el orden en que se llaman.
  - Cubre parte de lo que motivaba la fila 43 (`extension-refresh-guard`) en un único contexto, el fondo, sin el
    compare-and-set en `storage.local`. La fila 43 sigue aparcada y, si se reabre, parte de este texto.
- **Un token rotado que llega se guarda.** Con la época intacta y antes del tope, entre `response.json()` resuelto y
  `writeSession` no se mira ningún `signal` de quien espera. Si la respuesta llega completa, aunque nadie la espere,
  la sesión se escribe. Si el plazo del intento vence a mitad del cuerpo, la respuesta no llegó y el reintento
  inmediato la recupera.
- **Rechazos del servidor que cierran la sesión (H5).** Un `401` `invalid_refresh` del refresh borra la sesión
  guardada (si la época no cambió), igual que un `409` agotado (`onRetriesExhausted`, ya existente). Las dos salidas
  llevan al login con `sessionExpired` (D5). Hoy un `401` del refresh deja la sesión inválida guardada, y el
  siguiente arranque muestra la vista de guardado con una sesión que no sirve.
- **El mutex se libera.** `createSingleFlight` suelta el vuelo en su `finally`, y el vuelo siempre termina antes de su
  tope de 25 s o cuando lo aborta un login o logout. El siguiente `refresh()` hace una petición nueva.
- **Sin rechazos sin manejar.** `waitWithin` se suscribe al vuelo con `Promise.race`, así que su rechazo queda
  manejado aunque quien esperaba ya se haya ido. Vitest falla con un `unhandledRejection`, y un test lo cubre.

*Descartadas:* (a) Pasar el `signal` de la operación al refresh. Traba o rompe a los demás que esperan y descarta
rotaciones confirmadas. (b) Refresh sin plazo. Un servidor colgado retiene el mutex sin límite. (c) Borrar la sesión
ante un refresh vencido. Obliga a reloguear por un fallo de red, cuando ADR-072 permite recuperarla. (d) Plazo por
intento de 15 s sin reintento (versión previa a la ronda 1). Un refresh cortado después de rotar se presentaba otra
vez pasados los 10 s y costaba la sesión (H1). (e) Plazo por intento de 8 s (ronda 1). Dejaba solo 2 s de margen
para el tránsito del reintento (R3). (f) Single-flight por época sin abortar el vuelo viejo (ronda 1). Dejaba dos
refresh en paralelo, y los reintentos del viejo releían la sesión y mandaban el token de la cuenta nueva (R1). (g)
Compare-and-set en `storage.local`. Es el alcance de la fila 43, y con un solo contexto escritor la época en memoria
alcanza.

### D5. Textos por clase de fallo en `mapActionError`

`mapActionError(action, failure)` mira primero `background_unavailable`, después un fallo de transporte (`timeout` o
`network_error` **sin** `status`, D2) y por último el `status`:

| Acción | Fallo | Clave | Vista después |
|---|---|---|---|
| login | `background_unavailable` | `backgroundUnavailable` | login (con error) |
| login | `timeout` sin `status` | `apiUnavailable` | login (con error) |
| login | `network_error` sin `status` | `apiUnreachable` | login (con error) |
| login | `status` 401 o 400 | `loginError` | login (con error) |
| login | `status` 429 | `tooManyAttempts` | login (con error) |
| login | `status` ≥ 500 | `apiUnavailable` | login (con error) |
| login | otro (403, 404, 415, sin `status` ni `code`) | `loginFailed` | login (con error) |
| save | `background_unavailable` | `backgroundUnavailable` | guardado (con error) |
| save | `timeout` sin `status` | `saveUnconfirmed` | guardado (con error) |
| save | `network_error` sin `status` | `apiUnreachable` | guardado (con error) |
| save | `session_replaced` sin `status` | — | guardado (sin mensaje) |
| save | `status` 401 | `sessionExpired` | login |
| save | `status` 409 con `code` `refresh_conflict` | `sessionExpired` | login |
| save | `status` 429 | `saveRateLimited` | guardado (con error) |
| save | `status` ≥ 500 | `saveUnconfirmed` | guardado (con error) |
| save | otro | `saveError` | guardado (con error) |
| logout | `background_unavailable` | `logoutError` | guardado (con error) |
| logout | otro `!ok` (incluidos `timeout`, `network_error`, `5xx`) | — | login |

- **Login.** Solo `401` y `400` son de credenciales o de formulario: `invalid_credentials` y `validation_error`.
  `403` (`csrf_header_missing`) o `404` (origen de API mal configurado) son fallos del cliente o del build, y
  culpar a las credenciales sería mentir. Por eso van a `loginFailed`, que ofrece entrar desde la web (PO4). Un
  `timeout` y un `5xx` comparten `apiUnavailable`, porque piden lo mismo al usuario (PO3). El `code` `timeout` se
  conserva en el resultado para tests y diagnóstico.
- **Guardado sin confirmar.** Con un `timeout` o un `5xx`, la escritura pudo llegar al servidor: el plazo puede vencer
  con la respuesta en camino, y un `502`/`504` de un proxy puede llegar después de procesar. Reintentar es seguro,
  porque la deduplicación de ADR-008 devuelve `already_there`, y el popup lo dice («Ya lo tenías guardado aquí»). El
  texto pide pulsar «Guardar» otra vez sin prometer nada técnico (PO1). Un `network_error` usa el texto de conexión,
  que también invita a reintentar.
- **Sesión perdida al guardar (H5).** Un `409` `refresh_conflict` solo llega al popup después de agotar los
  reintentos, con la sesión ya borrada. Mostrar `saveError` dejaba la vista de guardado con una sesión inexistente.
  Va al login, igual que un `401`.
- **Sesión reemplazada (R8).** Un `session_replaced` solo llega a un guardado que esperaba un refresh cuando el
  usuario cerró sesión o entró con otra cuenta. No es un error del guardado que haya que explicar: la vista queda como
  está, sin mensaje, y la acción que reemplazó la sesión ya muestra su propia vista.
- **Logout.** `ExtensionApi.logout` borra la sesión en un `finally`, así que con la API caída o fuera de plazo la
  sesión de la extensión ya está cerrada y el login es la vista honesta. El refresh token sigue vivo en el servidor
  hasta su caducidad, pero ya no está en la extensión. Si hace falta avisarlo, es la Q3.
- **429.** En el login, el texto pide esperar unos minutos; la ventana del límite es de 15 min (ADR-020 §5). En el
  guardado, un texto propio que no habla de «intentos» (PO2). Hoy `POST /api/links` no tiene límite: el texto cubre
  un límite futuro o uno de un proxy. No se muestra el `Retry-After` (Q4).

`ACTION_MESSAGE_KEYS` se exporta como lista `as const`, y `ActionMessageKey` se deriva de ella. `popup.ts` ya le pasa
a `mapActionError` el `error` del resultado (login, logout) o el `Error` con `status` y `code` que lanza
`bridge.saveLink`, así que no debería cambiar (D6).

*Descartadas:* (a) Textos distintos para `timeout` y `5xx` en el login (versión previa al debate). Pedían lo mismo al
usuario (PO3). (b) Mostrar el `message` de la API. Lo prohíbe la fila 45 (H13).

### D6. El popup no cambia salvo que haga falta

El cableado de la fila 45 ya:

- llama a `mapActionError` en los tres handlers;
- pinta solo `t(clave)`;
- apaga el indicador y rehabilita los botones en `finally`.

Con el tipo `ActionMessageKey` ampliado, `showError` acepta las claves nuevas sin cambios. La tarea 2.3 lo comprueba
(typecheck, build y simulación). Solo toca `popup.ts` si algo no encaja.

### D7. Claves nuevas y guardia de cobertura

Seis claves en `public/_locales/{es,en}/messages.json`, cada una con su `description`. Usan el mismo tuteo que las de
la fila 45 (textos ajustados en el debate: PO1-PO4):

| Clave | ES | EN |
|---|---|---|
| `loginFailed` | No se pudo iniciar sesión desde la extensión. Inténtalo de nuevo o entra desde la web de LinkVault. | Could not sign in from the extension. Try again or sign in on the LinkVault website. |
| `tooManyAttempts` | Demasiados intentos. Espera unos minutos y vuelve a intentarlo. | Too many attempts. Wait a few minutes and try again. |
| `apiUnreachable` | No se pudo conectar con LinkVault. Revisa tu conexión y vuelve a intentarlo. | Could not reach LinkVault. Check your connection and try again. |
| `apiUnavailable` | LinkVault no responde ahora. Inténtalo de nuevo en unos minutos. | LinkVault is not responding right now. Try again in a few minutes. |
| `saveUnconfirmed` | No sabemos si se guardó. Pulsa Guardar otra vez: si ya estaba, te lo diremos. | We couldn't confirm the save. Press Save again: if it's already there, we'll tell you. |
| `saveRateLimited` | Guardaste muchos links seguidos. Espera unos minutos y vuelve a intentarlo. | You saved many links in a row. Wait a few minutes and try again. |

`locales.spec.ts` (fila 45) ya exige el mismo juego de claves en `es` y `en`. Se suma un caso: toda clave de
`ACTION_MESSAGE_KEYS` existe con `message` no vacío en los dos idiomas. Sin él, una clave que el popup puede mostrar y
que falta en los dos archivos pasaría la paridad y `t()` devolvería `''`.

### D8. Verificación manual con el arnés `sim/`, copiado y con modos de la API

Se copian `server.mjs`, `stub.js` y `sim.html` de `openspec/changes/archive/2026-11-30-extension-popup-error/sim/` a
`openspec/changes/extension-api-errors/sim/`. La carpeta archivada no se toca. El proxy `/api` de `server.mjs` gana un
control de modos, `GET /__sim/api?mode=…&path=…&once=1`, que se llama desde la consola de la página:

- `ok`: proxy normal hacia la pila e2e (`:3100`);
- `down`: cierra el socket sin responder (`network_error`);
- `status=503` y `status=429`: responden ese estado con un cuerpo JSON de error de la API (`internal_error`,
  `too_many_attempts` con `Retry-After`), sin llegar a la API;
- `hang`: acepta y no responde nunca (`timeout`);
- `delay=<ms>`: reenvía a la API enseguida y retrasa solo la respuesta. Así la escritura llega al servidor y la
  respuesta vence el plazo;
- `path=<prefijo>`: aplica el modo solo a esa ruta, por ejemplo `/api/auth/extension/refresh`; el resto va en `ok`;
- `once=1`: aplica el modo solo a la próxima petición que coincida y después vuelve a `ok`. Hace falta para el paso
  de H1: el primer refresh rota en el servidor y vence, y el reintento inmediato pasa.

Para forzar un refresh, la simulación reemplaza el access token del `storage.local` del stub por un valor inválido
desde la consola, y la API responde `401`. Ningún token real entra en las capturas ni en el «Estado». El arnés no
entra en `apps/**`.

## Risks / Trade-offs

- **Refresh que vence dos veces seguidas.** Si los dos intentos vencen y el servidor rotó en alguno, el token guardado
  queda viejo. Un refresh posterior dentro de 10 s recibe un hermano; más tarde es reuso y revocación, y el popup pide
  login (`sessionExpired`). Con H1, hace falta una API que tarde más de 5 s dos veces seguidas. Riesgo aceptado.
- **La ventana se mide en el servidor (R3).** El cliente envía el reintento a más tardar a los 5000 ms del intento
  anterior, pero los 10 s de ADR-072 corren desde la rotación en el servidor. Si el reintento tarda en llegar más que
  el margen restante (red muy lenta en los dos tramos), el servidor lo ve como reuso y revoca la sesión. Riesgo
  aceptado: hace falta una red que tarde más de 5 s solo en el tránsito.
- **Primer POST procesado tarde (R9).** Si el primer refresh, ya abortado en el cliente, llega al servidor y se
  procesa más de 10 s después de la rotación hecha por el reintento, el servidor lo trata como reuso y revoca la
  sesión. Hace falta que la petición quede retenida en la red más de 10 s después de abortada. Riesgo aceptado.
- **El refresh sobrevive a quien lo esperaba.** La época en memoria y el abort del vuelo (D4) impiden que un logout o un
  login posterior queden pisados. No cubre otro contexto que escriba `storage.local` (hoy no hay ninguno: el popup no escribe la
  sesión), ni un fondo reiniciado a mitad de un vuelo, que pierde la época junto con el vuelo. El resto es la fila 43.
- **Mutex tomado hasta 25 s** en el peor caso (dos intentos colgados más `409` lentos). Las operaciones que esperan se
  cortan a sus 15 s y lo dicen.
- **Login vencido que sí entró.** La API pudo abrir la sesión. Esa sesión queda huérfana hasta su caducidad, y
  reintentar abre otra. Cada reintento cuenta en el límite de intentos (ADR-020 §5), y el `429` ya tiene texto propio.
  Riesgo aceptado.
- **Guardado vencido que sí entró.** Reintentar devuelve `already_there` (ADR-008), y el texto lo anticipa.
- **`network_error` por CORS.** Un `EXTENSION_CORS_ORIGINS` mal configurado (ADR-038 §6, ADR-047 §3) se ve como «No
  se pudo conectar con LinkVault». Le pasa al operador en desarrollo, no al usuario final. Riesgo aceptado.
- **El fondo detenido a mitad de una operación.** El popup recibe `background_unavailable` (fila 45). Riesgo aceptado.
- **«Un momento…» hasta 15 s** con la API colgada, frente a la espera sin límite de hoy. Q2 permite ajustarlo.
- **La simulación no es Chromium ni Firefox real.** Igual que en la fila 45: el navegador interno no carga
  extensiones unpacked. La prueba real queda para el owner (tarea 3.3) y no condiciona la fusión.
- **Conflicto de archivo con la fila 43.** `extension-refresh-guard` (aparcada) también modifica el requirement
  «Refresh single-flight en el cliente». Si se reabre, su delta debe partir del texto que deja este change, que ya
  incluye la época de sesión.

## Open Questions

- **Q1 [bloqueante para `/opsx:apply`] ¿Se aplica antes de cerrar la fila 35?** Según ADR-048 y ADR-051, ningún
  change de otra fila entra antes de cerrar la fila 35 sin una excepción del owner.
  - (a) Excepción de la misma clase que ADR-055 §1 (solo la extensión, sin despliegue ni `platform/*`): aplicar y
    fusionar ya, después del #104.
  - (b) Esperar a cerrar 35c.

  **Recomendación: (a).** Es la misma clase que las filas 44 y 45, que el owner aprobó el 2026-11-27 y el
  2026-11-30. Cierra los dos pendientes que dejó la 45 (B5 y Q2), se limita a `apps/extension` y ninguna medición
  de 35b depende de él.

  Respuesta del owner (2026-11-30): «Aprobado, Q1 a Q6 en a, avancemos». Q1 = (a), Q2 = (a), Q3 = (a), Q4 = (a), Q5 = (a), Q6 = (a).
- **Q2 [no bloqueante] ¿Qué plazo para las llamadas a la API?**
  - (a) 15000 ms por operación; el refresh, 5000 ms por intento y 25000 ms por vuelo (D1, D4).
  - (b) 10000 ms por operación, igual que la restauración del SPA (ADR-020 §3).
  - (c) 30000 ms por operación.

  **Recomendación: (a).** (b) da más respuestas perdidas después de escrituras hechas, y (c) se acerca al umbral en
  que el navegador detiene el fondo y deja al usuario medio minuto mirando «Un momento…». El plazo por intento del
  refresh no se puede subir mucho de 5 s sin perder margen para que el reintento llegue dentro de la ventana de
  ADR-072 (H1, R3).
- **Q3 [no bloqueante] ¿Avisar en un logout que no llegó al servidor?**
  - (a) No: el popup muestra el login sin aviso, como hoy. La sesión de la extensión ya está borrada.
  - (b) Sí: el login muestra «Cerraste la sesión en este navegador, pero no se pudo avisar a LinkVault.»

  **Recomendación: (a).** El token ya no está en la extensión y la sesión del servidor caduca sola. Un aviso que no
  pide hacer nada solo confunde.
- **Q4 [no bloqueante] ¿Mostrar cuánto esperar ante un `429`?**
  - (a) No: texto fijo «Espera unos minutos».
  - (b) Sí: pasar `Retry-After` en el fallo y mostrarlo en minutos.

  **Recomendación: (a).** (b) suma un campo al resultado, un placeholder en dos idiomas y un caso de plural, para un
  caso raro en la extensión.
- **Q5 [no bloqueante] ¿La simulación condiciona la fusión?**
  - (a) Sí: el PR no se fusiona sin los pasos obligatorios de la tarea 3.2 hechos y con capturas (todos salvo el 7,
    que es opcional; PO6).
  - (b) No: alcanzan los tests de `lib/`.

  **Recomendación: (a),** como la Q3 de la fila 45. El abort real de un `fetch`, la reemisión del refresh y el texto
  que llega al popup solo se ven juntos ahí.
- **Q6 [no bloqueante] ¿Dónde queda D4?**
  - (a) En este `design.md`, más una línea en ADR-072 §Consecuencias que apunte a la fila 46.
  - (b) En un ADR nuevo, con el siguiente número libre al aplicar. Hay ramas en paralelo con números entre 056 y
    071 sin fusionar, así que el número se fija en ese momento.

  **Recomendación: (a).** D4 no cambia ninguna regla de ADR-072: la aplica a un cliente con plazo, aprovecha su
  ventana para el reintento y acota su riesgo.

Business coincidió con la recomendación (a) en Q1-Q6. Todas quedan para el owner.

## Debate ronda 1

Cerrado el 2026-11-30 con `critic` P0 = 0 y `business` V0 = 0. La sesión principal decidió como `reflect`. El detalle
está en la transcripción del debate.

| Id | Sev | Hallazgo (resumen) | Decisión | Motivo / dónde quedó |
|---|---|---|---|---|
| H1 | P1 | Un refresh cortado a los 15 s después de rotar en el servidor se presenta otra vez pasados los 10 s de ADR-072: reuso, revocación y aviso falso. Es una regresión que introduce el propio plazo | Aceptado | Intento de 8000 ms y un único reintento inmediato ante `timeout`, que cae dentro de la ventana (hermano o rotación normal). Tests en 1.3 y paso 9 de la 3.2 con `delay=17000&once=1` en el refresh, que condiciona la fusión (D4, spec, 1.3, 3.2) |
| H11 | P2 | El vuelo de refresh no tenía tope total: con `409` lentos podía retener el mutex unos 62 s | Aceptado con H1 | Tope del vuelo de 25000 ms y peor caso documentado (D4, Risks, spec) |
| H2 | P1 | La spec obligaba a guardar el token de un refresh tardío aunque entre medio hubiera un logout o un login de otra cuenta: resucita o pisa la sesión | Aceptado | Contador `sessionEpoch` en memoria; `login`/`logout` lo incrementan; `refreshOnce` no escribe si cambió; el single-flight no reutiliza un vuelo de otra época. Spec: «…salvo que la sesión se haya cerrado o reemplazado desde que empezó el refresh». 3 tests. Cubre parte del motivo de la fila 43, que sigue aparcada (D4, Risks, fila 46) |
| H3 | P1 | En los tests de la 1.3, el `401`, el plazo del refresh y el de la operación vencían en el mismo tick: el orden de los timers decidía el resultado | Aceptado | `401` a los 5000 ms, intento del refresh a 8000 ms, operación a 15000 ms y vuelo a 25000 ms; el `refresh()` público espera un vuelo ya abierto (1.3) |
| H4 | P1 | La 2.1 nombraba como «a ajustar» un test que no cambia; los que sí cambian son el de `save` `{ status: 500 }` → `saveError` y el de «only returns locale keys…», con su lista `allowed` fija | Aceptado | La 2.1 nombra esos dos y anota su cambio; `allowed` se arma con `ACTION_MESSAGE_KEYS` más `null` (2.1) |
| H5 | P1 | Un `409` `refresh_conflict` tras agotar reintentos llegaba al popup como `saveError` con la sesión ya borrada; un `401` del refresh no borraba la sesión | Aceptado entero | Fila de D5: `save` con `409` `refresh_conflict` → `sessionExpired` y login; el refresh borra la sesión ante `401` `invalid_refresh`, con test (D4, D5, spec, 1.3, 2.1) |
| H6 | P2 | Premisa inexacta: Chromium y Firefox rechazan con `AbortError` al abortar; `TypeError` es de red | Aceptado | Justificación corregida en D2; la falsación de la 1.2 ya no se atribuye a Firefox |
| H7 | P2 | Un `code` `timeout` que viniera del servidor se tomaría como fallo de transporte | Aceptado | Transporte solo sin `status`; test con `{ code: 'timeout' }` sin `status` y con `status` (D2, D5, spec, 2.1) |
| H8 | P2 | `ApiTransportError` podía arrastrar el error original como `cause`, con la URL o el texto del navegador | Aceptado | Constructor solo con `code`; test de `cause` `undefined` (D2, 1.1) |
| H9 | P2 | `waitWithin` con un `signal` ya abortado quedaba esperando | Aceptado | Rechaza enseguida sin registrar el listener; test (D1, 1.1) |
| H10 | P2 | La lista de casos de la 1.2 que caen sobre el código actual estaba incompleta | Aceptado | Caen los casos 1, 2, 3, 5, 6 y 7 (1.2) |
| PO1 | V1 | `saveUnconfirmed` sonaba técnico y prometía «no se duplica» | Aceptado | ES «No sabemos si se guardó. Pulsa Guardar otra vez: si ya estaba, te lo diremos.» / EN «We couldn't confirm the save. Press Save again: if it's already there, we'll tell you.» (D7, spec) |
| PO2 | V2 | Un `429` al guardar no es de «intentos» sino de demasiados links seguidos | Aceptado | Clave `saveRateLimited`. Nota de `reflect`: hoy `POST /api/links` no tiene límite (solo `/import`); el texto cubre uno futuro o de un proxy (D5, D7) |
| PO3 | V2 | `apiTimeout` y `apiUnavailable` pedían lo mismo al usuario | Aceptado | Fusionadas en `apiUnavailable` («LinkVault no responde ahora…»); el `code` `timeout` se conserva internamente (D5, D7) |
| PO4 | V2 | `loginFailed` no daba salida ante un `403`/`404` | Aceptado | «No se pudo iniciar sesión desde la extensión. Inténtalo de nuevo o entra desde la web de LinkVault.» (D7) |
| PO5 | V2 | Faltaba excluir de forma explícita una cola local de guardados pendientes | Aceptado | En Non-Goals y en Fuera de alcance de `proposal.md` |
| PO6 | V2 | El paso del refresh colgado (pestaña de red) no debía condicionar la fusión | Aceptado | El paso 7 de la 3.2 queda opcional; el nuevo paso 9 (H1) sí condiciona |
| Q1-Q6 | — | Preguntas al owner | Para el owner | Business coincide con (a) en todas; Q1 sigue bloqueante para `/opsx:apply` |

## Debate ronda 2

Ronda del `critic` sobre el design de la ronda 1: 1 P0, 2 P1 y 7 P2. La sesión principal, como `reflect`, aceptó
todos el 2026-11-30.

| Id | Sev | Hallazgo (resumen) | Decisión | Motivo / dónde quedó |
|---|---|---|---|---|
| R1 | P0 | Con el single-flight por época, el vuelo viejo seguía en paralelo: sus reintentos releían `readSession()` y mandaban el refresh token de la cuenta nueva B (lo rotaban y podían dejarlo superado: reuso y revocación), y su `onRetriesExhausted` borraba la sesión de B. Dos refresh en vuelo contradicen el requirement y ADR-072 | Aceptado | `login`/`logout` abortan el vuelo en curso (el `AbortController` del tope) además de subir la época; el vuelo lee el refresh token una vez al empezar y lo reutiliza; `onRetriesExhausted` y el `clearSession()` ante `401` comprueban la época. Tests «a previous-epoch flight never sends the new account's refresh token» y «409 exhaustion of a previous-epoch flight does not clear the new session» (D4, spec, 1.5) |
| R2 | P1 | El tope de 25 s no frenaba el bucle: su abort disparaba el reintento inmediato, el `sleep` de `409` no era abortable y, con el mutex ya suelto por `waitWithin`, el bucle seguía | Aceptado | Fin duro: `refreshWithRetries` mira `flight.expired()` antes de cada intento y después de cada `sleep`; el abort del tope no es un `timeout` reintentable; nada se escribe después del tope. Test: tope durante un intento o durante el `sleep` de un `409` → ningún `fetch` más hasta los 40000 ms (D4, spec, 1.3) |
| R3 | P1 | «Cae dentro de los 10 s» se mide en el servidor, no en el cliente; con 8 s de plazo el margen para el tránsito era de 2 s | Aceptado | `REFRESH_ATTEMPT_TIMEOUT_MS = 5000`; spec: «el reintento SHALL enviarse inmediatamente, a más tardar a los 5000 ms del intento anterior»; el resto, a Risks como riesgo aceptado; tiempos de la 1.3 sin ticks coincidentes (D4, Risks, spec, 1.3) |
| R4 | P2 | Un único contador mezclaba el reintento por `timeout` con los de `409` | Aceptado | Contadores separados; caso mixto `timeout` + 3 × `409` + éxito (D4, 1.3) |
| R5 | P2 | El test del tope dependía del jitter y de tiempos de `409` implícitos | Aceptado | `retryPolicy` con `random` fijo y tiempos de `409` explícitos (1.3) |
| R6 | P2 | En la 1.4, el quinto test («401 does not clear a session replaced by login») no se podía falsar, porque la guarda de época llegaba en el mismo paso | Aceptado | Se reordena: primero el `clearSession()` ante `401` y después la guarda de época, cada uno con su rojo (1.4) |
| R7 | P2 | `login` subía la época antes del `POST`: un login fallido descartaba el refresh de la sesión vigente | Aceptado | `login` sube la época solo después de un `POST` con éxito, justo antes de `writeSession`; `logout`, al empezar. 1 test (D4, 1.4) |
| R8 | P2 | El vuelo descartado por época rechazaba con `401 unauthorized` y el popup mostraba «La sesión caducó» a quien acababa de entrar | Aceptado | Código propio `session_replaced`, sin `status`; `mapActionError` lo traduce a vista de guardado sin mensaje. Fila de D5 y test (D3, D4, D5, spec, 1.4, 1.6, 2.1) |
| R9 | P2 | Riesgo residual: el primer `POST`, ya abortado, procesado en el servidor más de 10 s después de la rotación hecha por el reintento | Aceptado como riesgo | Risks, sin código |
| R10 | P2 | Un `await` entre la comparación de la época y `writeSession` dejaba colar un `login`/`logout` | Aceptado | Comparar y llamar a `writeSession` (o `clearSession`) en el mismo tick, sin `await` en medio (D4, 1.4) |

## Debate ronda 3

Ronda del `critic` sobre el design de la ronda 2: 0 P0, 2 P1 y 4 P2. La sesión principal, como `reflect`, aceptó
todos el 2026-11-30.

| Id | Sev | Hallazgo (resumen) | Decisión | Motivo / dónde quedó |
|---|---|---|---|---|
| S1 | P1 | Con el `401` a los 3000 ms, la versión sin `waitWithin` también respondía a los 15000 ms y el test no la distinguía | Aceptado | `401` a los 7000 ms: intentos que vencen a los 12000 y 17000 ms, operación a los 15000, respuesta tardía a los 16000 y tope a los 32000. Sin `waitWithin`, el fallo llega a los 17000 (sección 0 y 1.3) |
| S2 | P1 | Encadenar el abort del vuelo con el del intento usando `AbortSignal.any` rompe Firefox 121-123 (lo tiene desde la 124; el piso es 121) | Aceptado | Prohibido `AbortSignal.any`; el plazo del intento escucha el `abort` del vuelo, lo reenvía y quita el listener en `dispose()`; test que borra `AbortSignal.any` durante el caso (D4, 1.3) |
| S3 | P2 | El rechazo de un vuelo abortado podía pasar por `isTimeout` y reintentarse | Aceptado | El vuelo aborta con motivo (`'cap'` \| `'epoch'`) y traduce su rechazo por ese motivo antes de `isConflict`/`isTimeout` (D4, 1.3) |
| S4 | P2 | Un logout entre la apertura del vuelo y la lectura del token no encontraba vuelo que abortar | Aceptado | Época y `AbortController` del vuelo fijados de forma síncrona al abrirlo; test de logout entre apertura y lectura del token → ningún `fetch` (D4, 1.5) |
| S5 | P2 | En la 1.5, releer `readSession()` en cada intento no hacía caer el segundo caso, porque ese vuelo ya está abortado | Aceptado | Se quita el segundo caso de esa falsación (1.5) |
| S6 | P2 | El escenario «El plazo cubre la espera del refresh» seguía con el `401` a los 5000 ms | Aceptado | Pasa a 7000 ms (spec) |

CONVERGENCIA: SI
