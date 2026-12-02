## 0. Antes de aplicar

Cada tarea cabe en menos de una hora. En las de código, el test va **primero** y se lo ve fallar contra el código sin
arreglar; ese fallo se anota en el «Estado» de la tarea. Los guardias llevan su falsación: se rompe a propósito lo que
vigilan, se ve el rojo y se restaura. Las decisiones D1-D8 y el debate (ronda 1) están en `design.md`.

El orden es 1.1 → 1.2 → 1.3 → 1.4 → 1.5 → 1.6 → 2.1 → 2.2 → 2.3, con cada commit en verde (`extension:lint`, `typecheck` y
`test`). Los timers son falsos (`vi.useFakeTimers()`) en todo spec que mida un plazo. El `fetch` falso de esos specs
respeta `init.signal`: rechaza con un `DOMException` `AbortError` cuando se aborta. Los tiempos de cada caso se
escalonan para que nunca venzan dos plazos en el mismo tick (H3, R3, S1): `401` a los 7000 ms, intentos de refresh de
5000 ms (vencen a los 12000 y 17000 ms), operación a los 15000 ms, respuesta tardía del reintento a los 16000 ms y
tope del vuelo a los 32000 ms. Sin `any`. Prohibido `AbortSignal.any` (Firefox lo tiene desde la 124 y el piso de la
extensión es la 121; S2).

- [x] 0.1 [infra] La Q1 del `design.md` tiene respuesta del owner, anotada con fecha debajo de la Q1 en una línea
  que empieza por «Respuesta del owner (AAAA-MM-DD):». Lo mismo con Q2-Q6 si el owner las contesta. Si Q1 = (b), el
  change se detiene acá hasta que se archive la 35c. Si Q2 cambia algún valor, se cambia en D1/D4, en la spec y en las
  tareas 1.2-1.5 antes de seguir. Verificar: `grep -c "Respuesta del owner (20"
  openspec/changes/extension-api-errors/design.md` devuelve al menos `1` (antes, `0`).

## 1. Plazo y clasificación en el fondo

- [x] 1.1 [frontend] **Plazo y error de transporte (D1, D2).** Primero crear `apps/extension/src/lib/deadline.spec.ts`
  con estos casos:
  - «createDeadline aborts its signal at 15000 ms and not at 14999 ms»;
  - «createDeadline dispose clears the timer and leaves no pending timers» (`vi.getTimerCount()` es `0`);
  - «waitWithin resolves with the promise when it settles before the deadline»;
  - «waitWithin rejects with ApiTransportError timeout when the deadline expires first and the promise keeps
    running»;
  - «waitWithin rejects at once when the signal is already aborted» (H9);
  - «waitWithin does not leave an unhandled rejection when the promise rejects after the deadline»;
  - «ApiTransportError takes only a code, sets a fixed message and has no cause» (`error.cause` es `undefined`; H8).

  El spec cae al importar. Después:
  - crear `src/lib/transport-error.ts` con `ApiTransportError(code)`;
  - en `src/lib/messaging.ts`, exportar `API_TIMEOUT = 'timeout'` y `API_NETWORK_ERROR = 'network_error'`;
  - crear `src/lib/deadline.ts` con `createDeadline(ms)` (`signal`, `expired()`, `dispose()`) y
    `waitWithin(promise, deadline)`, que quita su listener de `abort` al resolverse.

  Verificar: `pnpm nx run extension:test --skip-nx-cache`, `extension:typecheck` y `extension:lint` verdes.
  Falsación: no limpiar el timer en `dispose()` hace caer el segundo caso; no mirar `signal.aborted` al entrar hace
  caer el quinto; no suscribirse a la promesa en `waitWithin` hace caer el sexto; aceptar un segundo parámetro y
  pasarlo como `cause` hace caer el séptimo. Restaurar.

  Estado (2026-11-30): rojo inicial: deadline.spec.ts caía al importar (Cannot find module './deadline'). Falsación hecha y restaurada: dispose() sin clearTimeout cae el segundo caso (y el de waitWithin que resuelve); sin mirar signal.aborted al entrar cae el quinto (timeout del test); sin suscripción al rechazo en waitWithin cae el sexto; un segundo parámetro cause cae el séptimo (por la aridad del constructor, el test no pasa un segundo argumento). test, typecheck y lint verdes.

- [x] 1.2 [frontend] **`requestJson` con `signal` y plazo por operación (D1, D2).** Primero agregar a
  `apps/extension/src/lib/api.spec.ts`:
  1. «saveLink aborts the fetch and fails with timeout at 15000 ms». El `init.signal` del `fetch` queda `aborted`, y
     el error es `ApiTransportError` con `code` `timeout`;
  2. «saveLink returns the response that arrives at 14999 ms and leaves no pending timers»;
  3. «login fails with network_error and a fixed message when fetch rejects before the deadline». La contraseña
     `s3cret-sim` va en el login y el rechazo lleva ese texto en su `message`; se comprueba que
     `JSON.stringify(error)`, `error.message` y `error.cause` no contienen `s3cret-sim` ni la URL;
  4. «a 429 and a 503 keep ApiHttpError with their status and code»;
  5. «saveLink sends a single POST /api/links when the deadline expires» (no reintenta);
  6. «logout clears the stored session when the request fails with network_error or timeout»;
  7. «listGroups fails with timeout at 15000 ms».

  Caen sobre el código actual los casos 1, 2, 3, 5, 6 y 7 (H10): no hay `signal`, el `TypeError` sale tal cual, o la
  operación no termina. Anotar el fallo. Después, en `api.ts`:
  - exportar `API_OPERATION_TIMEOUT_MS = 15_000` y re-exportar `ApiTransportError`;
  - abrir un `createDeadline` en `login`, `logout`, `listGroups` y `saveLink` y cerrarlo en `finally`;
  - pasar el `signal` a `requestJson`, y de ahí a `init.signal`;
  - clasificar según la tabla de D2 (`fetch` rechaza → `timeout` si el plazo propio venció, si no `network_error`).

  En esta tarea el refresh todavía no recibe nada. Verificar: `extension:test --skip-nx-cache`,
  `extension:typecheck` y `extension:lint` verdes. Falsación: no pasar el `signal` al `fetch` hace caer el caso 1;
  clasificar como `network_error` todo rechazo, sin mirar el plazo propio, hace caer el caso 1 (el `fetch` falso
  rechaza con `AbortError`, como Chromium y Firefox; H6). Restaurar.

  Estado (2026-11-30): rojo inicial sobre el código de la 1.1: caían 7 casos (los 7 de la lista, más el de la constante `API_OPERATION_TIMEOUT_MS`). El caso 2 (14999 ms) pasaba en runtime sobre el código viejo, así que se reforzó para exigir que el `fetch` reciba un `signal` sin abortar (H10: no caía como decía la tarea). Falsación hecha y restaurada: no pasar `signal` al `fetch` cae 5 casos (1, 2, 6, 7 y el del POST único); clasificar todo rechazo como `network_error` cae 4 (1, 5, 6 y 7). test, typecheck y lint verdes.

- [x] 1.3 [frontend] **Refresh con plazo por intento, reintento inmediato y fin duro (D4, H1, H11, R2-R5).** Primero
  agregar a `refresh.spec.ts`, con `retryPolicy` de `random` fijo (`() => 0.5`) y esperas de `409` explícitas (R5):
  - «refreshWithRetries retries a timeout once with no delay and then gives up» (2 llamadas, ninguna espera en
    `sleep`, sin `onRetriesExhausted`);
  - «refreshWithRetries keeps separate counters for timeout and 409» (`timeout`, 3 × `409` y éxito: 5 llamadas y
    éxito; R4);
  - «refreshWithRetries stops before an attempt and after a 409 sleep once the flight expired» (R2).

  Y a `api.spec.ts`, con el `saveLink` empezando en 0, el `401` a los 7000 ms, el primer intento de refresh vencido
  a los 12000 ms, la operación a los 15000 ms, el reintento vencido a los 17000 ms y el tope del vuelo a los 32000 ms
  (R3, S1). La versión que espera el refresh sin `waitWithin` falla porque responde a los 17000 ms y no a los 15000:
  - «a refresh attempt that never answers is aborted at 5000 ms and retried at once» (el segundo `fetch` sale en el
    mismo instante del abort del primero);
  - «a refresh whose first attempt times out after the server rotated stores the token of the immediate retry» (el
    servidor falso devuelve un hermano al segundo intento);
  - «two refresh timeouts keep the stored session and release the mutex» (2 `fetch` de refresh; el siguiente
    `refresh()` hace un `fetch` nuevo);
  - «the flight cap during an attempt or a 409 sleep sends no more fetches until 40000 ms and writes nothing» (R2);
  - «a save whose refresh hangs fails with timeout at 15000 ms»;
  - «the caller deadline does not abort the shared refresh fetch» (el `signal` del reintento sigue sin abortar a los
    15000 ms);
  - «a refresh response that arrives after the caller timed out is written to storage» (respuesta del reintento a los
    16000 ms);
  - «public refresh waiting on an already open flight fails with timeout at its own deadline»;
  - «no unhandled rejection when the refresh fails after its caller left»;
  - «the attempt deadline forwards the flight abort without AbortSignal.any». El caso borra `AbortSignal.any` de
    `globalThis` mientras corre y lo restaura; el abort del vuelo aborta el `fetch` del intento, y tras `dispose()` el
    `signal` del vuelo no conserva el listener (S2);
  - «a flight aborted by the cap or by an epoch change rejects by its reason before isConflict or isTimeout» (`cap`
    → `timeout` sin reintento; `epoch` → `session_replaced`; S3).

  Anotar cuáles caen sobre el código de la 1.2 (como mínimo, todos los de `refresh.spec.ts` y el primero, el cuarto
  y el quinto de `api.spec.ts`). Después:
  - en `refresh.ts`, opción `isTimeout` en `refreshWithRetries` con su propio contador (un reintento inmediato), y
    opción `expired()` que se mira antes de cada intento y después de cada `sleep`;
  - en `api.ts`, exportar `REFRESH_ATTEMPT_TIMEOUT_MS = 5_000` y `REFRESH_FLIGHT_TIMEOUT_MS = 25_000`. Cada vuelo
    tiene un `AbortController` que aborta con un motivo (`'cap'` | `'epoch'`); el rechazo se traduce por ese motivo
    antes de `isConflict`/`isTimeout`, así que el abort por tope no cuenta como `timeout` reintentable (S3). El plazo
    de cada intento escucha el `abort` del vuelo y lo reenvía a su propio `AbortController`, y `dispose()` quita ese
    listener; nada usa `AbortSignal.any` (S2). `refreshOnce` abre su
    propio plazo y no recibe ningún `signal` de quien lo espera. Nada se escribe después del tope;
  - `authorizedJson` y el `refresh()` público esperan `runRefresh()` con `waitWithin(…, deadline)` y no llaman al
    refresh si el plazo ya venció.

  Verificar: `extension:test --skip-nx-cache`, `extension:typecheck` y `extension:lint` verdes, y los casos previos
  de `refresh.spec.ts` sin cambios y en verde. Falsación:
  - quitar el reintento ante `timeout` hace caer el segundo y el tercer caso de `api.spec.ts`;
  - compartir el contador de `timeout` y de `409` hace caer el segundo de `refresh.spec.ts`;
  - no mirar `expired()` después del `sleep` hace caer el tercero de `refresh.spec.ts` y el cuarto de `api.spec.ts`;
  - pasar el `signal` de la operación a `refreshOnce` hace caer el sexto y el séptimo de `api.spec.ts`.

  Restaurar.

  Estado (2026-11-30): rojo inicial sobre el código de la 1.2: caían los 3 casos nuevos de `refresh.spec.ts` y los 12 de `api.spec.ts` (todos los de la lista salvo la mitad `epoch` del último; ver desvío). Los casos previos de `refresh.spec.ts` siguen en verde y sin cambios. Falsación hecha y restaurada: no pasar `isTimeout` cae 6 casos de `api.spec.ts` (los de reintento inmediato, token del reintento, dos timeouts, guardado con refresh colgado, plazo del llamador y respuesta tardía); compartir hueco entre `timeout` y `409` (`delaysMs[conflicts + timeouts]`) cae el segundo de `refresh.spec.ts`; quitar la comprobación de `expired()` cae el tercero de `refresh.spec.ts`, el del tope y el de abort por tope de `api.spec.ts`; hacer que el plazo del llamador aborte el vuelo cae el sexto y el séptimo. Desvíos: (1) la comprobación de `expired()` «después de cada sleep» es la del tope del bucle (un solo punto cubre ambos casos, y la falsación se hace sobre ese punto); (2) la mitad `epoch` del caso «a flight aborted by the cap or by an epoch change…» no se puede ejercitar hasta que login/logout abortan el vuelo y existe `SessionReplacedError` (1.4/1.5): aquí queda cubierta la mitad `cap` y la de `epoch` se agrega en la 1.5 junto a «logout aborts the refresh flight in progress». test, typecheck y lint verdes.

- [x] 1.4 [frontend] **Rechazos del refresh y época de sesión (D4, H2, H5, R6-R8, R10).** En dos pasos, para que
  cada guardia tenga su rojo (R6):
  1. Primero agregar a `api.spec.ts` «a 401 invalid_refresh from the refresh clears the stored session». Cae sobre
     el código de la 1.3. Implementar el `clearSession()` ante un `401` del endpoint de refresh.
  2. Después agregar:
     - «a refresh response that arrives after logout is not written»;
     - «a refresh response of account A that arrives after login of account B is not written»;
     - «a refresh requested after a login does not reuse the flight of the previous epoch»;
     - «a 401 from the refresh does not clear a session replaced by a login in the meantime»;
     - «a failed login neither bumps the epoch nor discards the flight» (R7);
     - «a flight discarded by epoch rejects with session_replaced» (sin `status`; R8).

     Los seis caen sobre el código del paso 1; el cuarto cae porque el paso 1 borra sin mirar la época. Después, en
     `api.ts`:
     - contador `sessionEpoch` en memoria: `logout` lo sube al empezar, y `login` solo después de un `POST` con
       éxito, justo antes de `writeSession`;
     - el vuelo guarda su época y solo se reutiliza dentro de ella;
     - `SessionReplacedError` en `transport-error.ts` y `SESSION_REPLACED = 'session_replaced'` en `messaging.ts`;
     - la comparación de época y la llamada a `writeSession` o `clearSession` van en el mismo tick, sin `await` en
       medio (R10).

  Verificar: `extension:test --skip-nx-cache`, `extension:typecheck` y `extension:lint` verdes. Falsación:
  - quitar el `clearSession()` ante `401` hace caer el caso del paso 1;
  - no subir la época en `logout` hace caer el primero del paso 2;
  - no indexar el vuelo por época hace caer el tercero;
  - quitar la comprobación de época del `clearSession()` hace caer el cuarto;
  - subir la época antes del `POST` del login hace caer el quinto.

  Restaurar.

  Estado (2026-11-30): rojo del paso 1: «a 401 invalid_refresh from the refresh clears the stored session» caía sobre el código de la 1.3 (la sesión seguía guardada); tras implementar el `clearSession()` pasó. Rojo del paso 2 sobre el código del paso 1: caían 5 de los 6 casos (el de login fallido pasa sobre el código sin época, porque no hay nada que subir; es un guardia que solo cae al romper a propósito, ver falsación). Falsación hecha y restaurada: quitar el `clearSession()` ante 401 cae el caso del paso 1; no subir la época en `logout` cae «after logout» y «discarded by epoch»; no indexar el vuelo por época cae «does not reuse the flight»; quitar la comprobación de época del `clearSession()` cae «does not clear a session replaced by a login»; subir la época antes del POST del login cae «a failed login neither bumps the epoch…». `SessionReplacedError` (`transport-error.ts`) y `SESSION_REPLACED` (`messaging.ts`) quedan creados. Comparación de época y `clearSession`/`writeSession` en el mismo tick. test, typecheck y lint verdes.

- [x] 1.5 [frontend] **Login y logout abortan el vuelo; un solo token por vuelo (D4, R1).** Primero agregar a
  `api.spec.ts`:
  - «logout aborts the refresh flight in progress». El `signal` del intento queda abortado y el vuelo rechaza con
    `session_replaced`;
  - «a previous-epoch flight never sends the new account's refresh token». El vuelo de A está en un `sleep` de
    `409` cuando entra B; solo las peticiones del vuelo nuevo llevan el token de B;
  - «409 exhaustion of a previous-epoch flight does not clear the new session»;
  - «every attempt of a flight sends the refresh token read when it started»;
  - «a logout between opening a flight and reading its token sends no refresh fetch» (S4).

  Anotar cuáles caen sobre el código de la 1.4 (como mínimo, el primero, el segundo, el cuarto y el quinto). Después, en
  `api.ts`:
  - `login`, al subir la época, y `logout` llaman a `abort()` del `AbortController` del vuelo en curso;
  - la época del vuelo y su `AbortController` se fijan de forma síncrona al abrirlo, antes de cualquier `await` (S4);
  - el vuelo lee el refresh token una vez al empezar y lo pasa a cada intento, y no envía nada si ya está abortado;
  - `onRetriesExhausted` comprueba la época antes de `clearSession()`.

  Verificar: `extension:test --skip-nx-cache`, `extension:typecheck` y `extension:lint` verdes. Falsación:
  - volver a leer `readSession()` en cada intento hace caer el cuarto caso (S5);
  - fijar la época después del primer `await` hace caer el quinto;
  - quitar la comprobación de época de `onRetriesExhausted` hace caer el tercero;
  - no abortar el vuelo en `logout` hace caer el primero.

  Restaurar.

  Estado (2026-11-30): rojo inicial sobre el código de la 1.4: caían 4 de los 6 casos (el primero, el del token del vuelo previo —«a previous-epoch flight never sends…»—, el de «every attempt…» y el de S4 «a logout between opening a flight and reading its token…»); «409 exhaustion of a previous-epoch flight…» y la mitad `epoch` de S3 («a flight aborted by an epoch change rejects session_replaced and not timeout», agregada aquí, ver 1.3) ya pasaban sobre el código de la 1.4 porque la 1.4 traduce por época al rechazar. Falsación hecha y restaurada: releer `readSession()` en cada intento cae «every attempt…»; registrar el vuelo después de un `await` (época y `AbortController` no síncronos) cae el de S4; no abortar el vuelo en `logout` cae el primero, la mitad `epoch` de S3 y el de S4. Desvío: quitar la comprobación de época de `onRetriesExhausted` NO cae el tercero. Con el abort de `login`/`logout`, un vuelo de otra época siempre sale por la traducción del abort antes de llegar a `onRetriesExhausted`, así que esa guarda queda como defensa en profundidad sin camino que la ejercite desde un test. `refreshOnce` ya no lee la sesión: el vuelo la lee una vez (`executeFlight`) y no envía nada si ya está abortado. test, typecheck y lint verdes.

- [x] 1.6 [frontend] **`toMessageFailure` en `lib/` (D3).** Primero crear
  `apps/extension/src/lib/message-failure.spec.ts`:
  - «toMessageFailure keeps status, code and message of an ApiHttpError»;
  - «toMessageFailure maps ApiTransportError timeout and network_error to their code without status»;
  - «toMessageFailure maps SessionReplacedError to session_replaced without status» (R8);
  - «toMessageFailure maps any other error to a fixed message without copying it» (un `Error('s3cret-sim')`; el
    resultado no contiene `s3cret-sim`).

  Agregar además a `messaging.spec.ts`: «normalizeBackgroundResult passes timeout, network_error and
  session_replaced codes through».
  El spec nuevo cae al importar. Después, crear `src/lib/message-failure.ts` con `toMessageFailure`, y en
  `src/background/service-worker.ts` reemplazar `toFailure` por el import, sin tocar nada más del listener.
  Verificar: `extension:test --skip-nx-cache`, `extension:typecheck`, `extension:lint`, `extension:build` y
  `extension:build-firefox` verdes; `grep -n "function toFailure" apps/extension/src/background/service-worker.ts`
  sin resultados. Falsación: copiar `error.message` en el caso genérico hace caer el tercero; agregar `status: 0` a
  los fallos de transporte hace caer el segundo. Restaurar.

  Estado (2026-11-30): rojo inicial: `message-failure.spec.ts` caía al importar (Cannot find module './message-failure'). El caso nuevo de `messaging.spec.ts` pasó desde el inicio (es un guardia: `normalizeBackgroundResult` ya dejaba pasar `code` string sin `status`; no cae sobre código sin cambios, como anticipa D3). Falsación hecha y restaurada: copiar `error.message` en el caso genérico cae el cuarto caso (el tercero de la tarea, «any other error»); agregar `status: 0` a los fallos de transporte cae el segundo y el de `SessionReplacedError`. `grep -n "function toFailure"` en el service worker sin resultados. test, typecheck, lint, build y build-firefox verdes.

## 2. Textos en el popup

- [x] 2.1 [frontend] **`mapActionError` por clase de fallo (D5).** Primero agregar a
  `apps/extension/src/lib/popup-state.spec.ts`, como tabla (`it.each`) con la tabla de D5:
  - «mapActionError maps login 401 and 400 to loginError»;
  - «mapActionError maps login network_error to apiUnreachable, timeout and 5xx to apiUnavailable and 429 to
    tooManyAttempts, never to loginError»;
  - «mapActionError maps other login failures to loginFailed» (`403`, `404`, sin `status` ni `code`);
  - «mapActionError maps save timeout and 5xx to saveUnconfirmed, network_error to apiUnreachable and 429 to
    saveRateLimited»;
  - «mapActionError maps save 401 and 409 refresh_conflict to sessionExpired with the login view» (H5);
  - «mapActionError maps logout timeout, network_error and 5xx to the login view without a message»;
  - «mapActionError maps save session_replaced to the save view without a message» (R8);
  - «mapActionError treats timeout or network_error as transport only without a status» (`{ code: 'timeout' }` en
    login → `apiUnavailable`; `{ code: 'timeout', status: 401 }` en login → `loginError`; `{ code: 'timeout',
    status: 400 }` en save → `saveError`; H7).

  Cambian dos casos existentes, y el cambio se anota en el «Estado» (H4):
  - «mapActionError maps save 401 to sessionExpired with the login view and other failures to saveError»: su
    expectativa de `{ status: 500 }` → `saveError` pasa a `saveUnconfirmed`; `{}` sigue en `saveError`;
  - «mapActionError only returns locale keys and never the failure message»: el `Set` `allowed` se arma con
    `ACTION_MESSAGE_KEYS` más `null`, en lugar de la lista fija.

  Los casos nuevos caen sobre el código actual. Después, en `popup-state.ts`, exportar `ACTION_MESSAGE_KEYS`
  (`as const`), derivar `ActionMessageKey` de ella e implementar la tabla de D5. Verificar: `extension:test
  --skip-nx-cache`, `extension:typecheck` y `extension:lint` verdes. Falsación: devolver `loginError` para todo `!ok`
  con `status` hace caer el segundo caso; tratar `timeout` como transporte aunque traiga `status` hace caer el
  último. Restaurar.

  Estado (2026-11-30): rojo inicial sobre el código actual: caían 19 casos (todos los nuevos salvo los que ya coincidían con el comportamiento previo, más los dos existentes cambiados). Cambios a casos existentes (H4): en «mapActionError maps save 401 to sessionExpired with the login view and other failures to saveError», `{ status: 500 }` pasa de `saveError` a `saveUnconfirmed` (`{}` sigue en `saveError`); en «mapActionError only returns locale keys and never the failure message», el `Set` `allowed` pasa a `[...ACTION_MESSAGE_KEYS, null]`. Se agregó un caso extra («keeps a 409 without refresh_conflict as saveError») y una fila `network_error` con `status` 429 en el caso de H7. Falsación hecha y restaurada: devolver `loginError` para todo fallo con `status` cae 6 casos de la tabla de login (el segundo y el tercero de la tarea); tratar `timeout` como transporte aunque traiga `status` cae el último. `popup.ts` compila sin cambios con el `ActionMessageKey` ampliado. Las claves nuevas aún no existen en `_locales` (2.2), por lo que el popup real mostraría vacío hasta esa tarea. test, typecheck y lint verdes.

- [x] 2.2 [frontend] **Textos ES/EN y guardia de cobertura (D7).** Primero agregar a
  `apps/extension/src/lib/locales.spec.ts` el caso «every ACTION_MESSAGE_KEYS entry exists with a non empty message
  in es and en». Cae porque faltan las seis claves (`loginFailed`, `tooManyAttempts`, `apiUnreachable`,
  `apiUnavailable`, `saveUnconfirmed`, `saveRateLimited`). Agregarlas con los textos de la tabla de D7 primero solo a
  `es`: cae el test de paridad existente, y ese fallo se anota. Después agregarlas a `en`. Cada clave lleva su
  `description`. Verificar: `extension:test --skip-nx-cache` verde. Falsación: borrar `saveUnconfirmed` de los
  **dos** idiomas deja verde la paridad y hace caer el caso nuevo. Restaurar.

  Estado (2026-11-30): rojo inicial: «every ACTION_MESSAGE_KEYS entry exists with a non empty message in es and en» caía por las seis claves faltantes. Al agregar las claves solo a `es` cayó la paridad existente («es and en locales define the same keys with non empty messages») además del caso nuevo; recién al agregarlas a `en` pasó todo. Textos exactos de D7, cada clave con su `description`. Falsación hecha y restaurada: borrar `saveUnconfirmed` de los dos idiomas deja verde la paridad y cae solo el caso nuevo. test, typecheck y lint verdes.

- [x] 2.3 [frontend] **Popup sin cambios o con el mínimo (D6).** Comprobar que `src/popup/popup.ts` compila con el
  `ActionMessageKey` ampliado y que los tres handlers pasan a `mapActionError` el fallo con `code` y `status`
  (`result.error` en login y logout; el `Error` de `bridge.saveLink` en guardar). Si algo no encaja, el cambio se
  limita a pasar el fallo. Ningún `textContent` recibe un `error.message`. Verificar: `extension:typecheck`,
  `extension:lint`, `extension:test`, `extension:build` y `extension:build-firefox` verdes; `git diff --stat
  origin/main -- apps/extension/src/popup` vacío o limitado a ese ajuste;
  `grep -n "error.message\|\.message" apps/extension/src/popup/popup.ts` sin asignaciones al DOM.

  Estado (2026-11-30): sin cambios en `src/popup/popup.ts`: compila con el `ActionMessageKey` ampliado y los tres handlers ya pasan a `mapActionError` el fallo con `code` y `status` (`result.error` en login y logout; el `Error` de `bridge.saveLink` en guardar). `git diff --stat c9a859ad..HEAD -- apps/extension/src/popup` (los commits de este change) vacío. Ojo: `git diff --stat origin/main -- apps/extension/src/popup` NO sale vacío porque la rama ya trae el cableado de la fila 45 (PR #104, anterior a este change y todavía sin fusionar en `origin/main`); no es un cambio de esta tanda. `grep -n "\.message" popup.ts` sin resultados: ningún `textContent` recibe un `error.message` (solo `t(clave)`). extension:test (118), typecheck, lint, build y build-firefox verdes. Las capturas y el recorrido quedan para la 3.x.

## 3. Verificación manual (simulación)

- [x] 3.1 [infra] **Arnés copiado y con modos de la API (D8).** Copiar `server.mjs`, `stub.js` y `sim.html` de
  `openspec/changes/archive/2026-11-30-extension-popup-error/sim/` a `openspec/changes/extension-api-errors/sim/`. La
  carpeta archivada no se toca: `git status` no la muestra. En `server.mjs`:
  - agregar `GET /__sim/api?mode=ok|down|hang&status=<n>&delay=<ms>&path=<prefijo>&once=1`, que fija el modo del
    proxy `/api` y responde el modo vigente en JSON;
  - `down` destruye el socket, `hang` no responde nunca, `status` responde ese estado con un cuerpo `{ code, message }`
    de la API (`503` → `internal_error`; `429` → `too_many_attempts` con `Retry-After: 900`), y `delay` reenvía la
    petición enseguida y retrasa solo la respuesta (si el cliente aborta, la petición a la API sigue y termina);
  - `once=1` aplica el modo solo a la próxima petición que coincida y después vuelve a `ok`;
  - comentar el uso en la cabecera.

  Ninguna credencial ni token real entra al arnés. Verificar: con `node
  openspec/changes/extension-api-errors/sim/server.mjs dist/apps/extension-firefox
  openspec/changes/extension-api-errors/sim`, `curl -s "http://localhost:4310/__sim/api?mode=hang"` devuelve el modo,
  y `curl -s -m 3 -o /dev/null -w "%{http_code}" http://localhost:4310/api/groups` agota los 3 s y escribe `000`;
  con `mode=hang&once=1`, la primera petición agota los 3 s y la segunda devuelve `401`. Si el servidor se arranca,
  se apaga al terminar.

  Estado (2026-11-30): hecho. Arnés copiado a `sim/`; la carpeta archivada no cambió. `server.mjs` suma
  `/__sim/api` con los modos pedidos y la cabecera de uso. `stub.js` suma `tab=<url>` (URL de la pestaña por query) y
  `__simBreakAccess()` (access token inválido para los pasos 7 y 9). Verificación: `mode=hang` devuelve el modo y
  `/api/groups` agota los 3 s con `000`; con `mode=hang&once=1`, la primera petición da `000` y la segunda `401`.

- [x] 3.2 [infra] **Recorrido con capturas** en el navegador interno, contra la pila e2e local (`:3100`), con el build
  de Firefox apuntando al proxy (`EXTENSION_API_BASE_URL=http://localhost:4310`) y una cuenta local de prueba creada
  para la ocasión. Guardar las capturas en `openspec/changes/extension-api-errors/sim/`:
  1. `mode=down` y «Entrar»: «No se pudo conectar con LinkVault…», no «Revisa el correo y la contraseña»; «Entrar»
     habilitado (`01-login-sin-red.jpg`);
  2. `status=503` y «Entrar»: «LinkVault no responde ahora…» (`02-login-api-503.jpg`);
  3. `status=429` y «Entrar»: «Demasiados intentos…» (`03-login-429.jpg`);
  4. `mode=ok` y contraseña incorrecta: «Revisa el correo y la contraseña», sin regresión
     (`04-login-credenciales.jpg`);
  5. sesión iniciada, `mode=hang` y «Guardar»: «Un momento…» durante unos 15 s, después «No sabemos si se guardó…» y
     «Guardar» habilitado (`05-guardar-colgado.jpg`);
  6. `delay=17000` y «Guardar» sobre una URL nueva: mismo texto a los 15 s. Después, `mode=ok` y «Guardar» otra vez:
     «Ya lo tenías guardado aquí» (`06-guardar-reintento-dedupe.jpg`);
  7. **opcional, no condiciona la fusión (PO6):** access token del stub reemplazado por un valor inválido,
     `mode=hang&path=/api/auth/extension/refresh` y «Guardar»: a los 15 s, «No sabemos si se guardó…». Después,
     `mode=ok`, esperar a que termine el vuelo y «Guardar»: un refresh nuevo en la pestaña de red y guardado correcto
     (`07-refresh-colgado.jpg`);
  8. `mode=down` y «Cerrar sesión»: vista de login; al reabrir el popup sigue sin sesión (`08-logout-sin-red.jpg`);
  9. **condiciona la fusión (H1):** access token del stub reemplazado por un valor inválido,
     `delay=17000&path=/api/auth/extension/refresh&once=1` y «Guardar» sobre una URL nueva. El primer refresh llega a
     la API y rota; el cliente lo aborta a los 5 s y reintenta enseguida; el reintento recibe un hermano (ADR-072
     §1). Resultado: «Guardado en LinkVault» antes de los 15 s, la sesión sigue viva al reabrir el popup y el log de
     la API muestra una reemisión, no un reuso ni una revocación (`09-refresh-lento-rota.jpg`).

  En ningún paso aparece `UNHANDLED` en `__simLog`. Anotar en el «Estado» la fecha y el resultado de cada paso, sin
  tokens, contraseñas ni correos reales. Según la Q5, los pasos 1-6, 8 y 9 condicionan la fusión.

  Estado (2026-11-30): hecho en el navegador interno, pila e2e local y build de Firefox contra el proxy; cuenta de
  prueba local creada para la ocasión y borrada su credencial al terminar. `UNHANDLED` en `__simLog`: 0 en todos los
  pasos.
  1. OK: «No se pudo conectar con LinkVault. Revisa tu conexión y vuelve a intentarlo.», «Entrar» habilitado.
  2. OK: «LinkVault no responde ahora. Inténtalo de nuevo en unos minutos.»
  3. OK: «Demasiados intentos. Espera unos minutos y vuelve a intentarlo.»
  4. OK: «No se pudo iniciar sesión. Revisa el correo y la contraseña.», sin regresión.
  5. OK: «Un momento…» con «Guardar» deshabilitado; a los 15064 ms, «No sabemos si se guardó…» y «Guardar» habilitado.
  6. OK: a los 15075 ms el mismo texto; con `mode=ok`, «Ya lo tenías guardado aquí».
  7. OK (opcional): con el refresh colgado, «No sabemos si se guardó…» a los 10158 ms y no a los 15 s: el `401` llega
     enseguida, así que los dos intentos de 5 s vencen antes que el plazo de la operación (D4, comportamiento
     esperado; el texto de la tarea suponía el orden de los tests). Con `mode=ok`, refresh nuevo `200` y `201`.
  8. OK: vista de login al instante y, al reabrir, sin sesión (almacenamiento vacío).
  9. OK: «Guardado en LinkVault» a los 5263 ms. Log de la API: refresh `200` (rotación, respuesta retenida por el
     proxy), a los 5 s «Refresh token reissued after a lost rotation response (… reissueCount=1)» con `200`, y
     `/api/links` `201`; sin reuso ni revocación. Al reabrir el popup la sesión sigue viva («Ya lo tenías guardado
     aquí»).

- [ ] 3.3 [infra] **Diferida al owner: prueba en navegadores reales.** El navegador interno no carga extensiones
  unpacked. No condiciona la fusión:
  - Chrome con `dist/apps/extension` unpacked y la API local parada: «Entrar» muestra el texto de conexión;
  - Firefox real (`about:debugging`) con el mismo recorrido.

  Anotar en el «Estado» la versión del navegador, la fecha y el resultado, sin credenciales. Si se archiva sin hacer,
  queda marcada como diferida en el archivo, igual que la 3.3 de la fila 45.

  Estado (2026-11-30): diferida al owner, no condiciona la fusión.

## 4. Cierre

- [x] 4.1 [infra] **Fila 46 al día y ADR-072.** En `docs/design-v0.2.md` §6, la fila 46 pasa de «candidata» a «Estado
  (AAAA-MM-DD): archivado» con el PR cuando se fusione, como las filas 44 y 45. Si Q6 = (a), agregar en ADR-072
  §Consecuencias una línea: «· **Aplicado a la extensión por `extension-api-errors` (fila 46):** intento de refresh
  de 5 s con un reintento inmediato dentro de la ventana, tope de 25 s por vuelo y época de sesión en memoria; el
  plazo de quien espera no aborta el refresh.» Verificar: `grep -n "^| 46 |" docs/design-v0.2.md` muestra el estado
  nuevo; con Q6 = (a), `grep -c "fila 46" docs/adr/ADR-072.md` devuelve `1`.

  Estado (2026-11-30): hecho. Fila 46 en «Estado (2026-11-30): archivado»; el PR se enlaza en un commit aparte.
  ADR-072 §Consecuencias con la línea de la fila 46 (`grep -c "fila 46"` = 1).

- [x] 4.2 [frontend] `pnpm nx affected -t lint,typecheck,test,i18n-check --base=origin/main` verde.
  `node node_modules/@fission-ai/openspec/bin/openspec.js validate extension-api-errors --strict --no-interactive`
  y `validate --all --strict --no-interactive` verdes. `bash infra/ci/repo-checks.sh` verde. Verificar: las cuatro
  salidas en el «Estado».
  Estado (2026-11-30): `nx affected -t lint,typecheck,test,i18n-check --base=origin/main` verde (lint, typecheck y
  test sobre 2 proyectos; `i18n-check` no afectado). `validate extension-api-errors --strict` verde. `validate --all
  --strict` verde tras sincronizar la spec principal. `repo-checks.sh`: «ok: 5 comprobaciones de repositorio
  ejecutadas».
