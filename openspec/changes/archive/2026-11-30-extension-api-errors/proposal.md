## Why

Son las dos ideas que quedaron anotadas en el `design.md` del change archivado `extension-popup-error` (fila 45): B5
y Q2. El owner pidió avanzar con ambas el 2026-11-30 («Avanza con ambas»).

**B5: el login culpa a las credenciales de cualquier fallo.** La fila 45 resolvió el caso en que el **fondo** no
responde (`background_unavailable`). Pero cuando el fondo sí responde y la **API** falla, `mapActionError`
(`apps/extension/src/lib/popup-state.ts`) trata todo `!ok` del login igual: «No se pudo iniciar sesión. Revisa el
correo y la contraseña.» (`loginError`). El código de la rama (sobre el #104) lo muestra así:

- `ExtensionApi.requestJson` (`src/lib/api.ts`) convierte una respuesta HTTP con error en `ApiHttpError(status,
  code)`. Si el `fetch` rechaza (sin conexión, DNS, CORS, conexión cortada), el `TypeError` sale tal cual.
- `toFailure` (`src/background/service-worker.ts`) pasa `status` y `code` de un `ApiHttpError`. Cualquier otro error
  llega al popup como `{ message }`, sin `code` ni `status`.
- En el popup, solo `background_unavailable` tiene texto propio en el login. Con la API caída, un `5xx`, un `429` del
  límite de intentos (ADR-020 §5, contadores compartidos con la extensión por ADR-038 §4) o una red caída, el texto
  sigue culpando a las credenciales. Quien lo lee vuelve a escribir la contraseña, y con el `429` empeora: cada
  intento consume el límite.
- En el guardado pasa algo parecido: todo lo que no es `401` ni `background_unavailable` da el `saveError` genérico.
  Con la red caída o la API sin responder, no dice por qué ni si el link pudo quedar guardado.

**Q2: las llamadas a la API no tienen plazo.** `requestJson` llama a `fetch` sin `signal`. Si la API acepta la
conexión y no responde, la operación espera lo que decida el navegador: el popup queda en «Un momento…» sin límite
claro, y el refresh single-flight (`src/lib/refresh.ts`, ADR-072) retiene el mutex mientras tanto. La fila 45
descartó a propósito un temporizador en el popup, porque mostraría error con la operación todavía en curso y sin
cortarla. El plazo tiene que abortar el `fetch` de verdad, dentro de `ExtensionApi`.

## What Changes

- **Plazo real en `ExtensionApi`:** cada operación que llama a la API (`login`, `logout`, `listGroups`, `saveLink`,
  `refresh`) tiene un plazo de 15000 ms para la operación entera. Al vencer, aborta sus `fetch` con un
  `AbortSignal`. El valor está justificado en el D1 del `design.md`.
- **Fallos de transporte clasificados:** un error nuevo `ApiTransportError` con `code` `timeout` o `network_error`,
  sin `status` y con un `message` fijo. Los códigos se exportan desde `lib/messaging.ts`, igual que
  `background_unavailable`. `toFailure` sale del service worker a un módulo puro de `lib/` con tests y deja de copiar
  el `message` de errores desconocidos. `normalizeBackgroundResult` no cambia: ya deja pasar `code` y `status`
  válidos.
- **Refresh con plazo sin trabar el mutex ni perder la sesión:** el refresh compartido tiene su propio plazo, de
  5000 ms por intento, y un fin duro a los 25000 ms para el vuelo entero; no recibe el plazo de quien lo espera. Un
  intento vencido se reintenta una sola vez y enseguida, para llegar dentro de la ventana de 10 s de ADR-072 §1 y no
  presentar después un token ya rotado (reuso y revocación). Todos los intentos usan el refresh token leído al
  empezar. Si quien espera se queda sin tiempo, deja de esperar con `timeout` y el refresh sigue. Si la respuesta
  llega completa, el token rotado se guarda, **salvo** que la sesión se haya cerrado o reemplazado desde que empezó el
  refresh: un contador de época en memoria lo detecta, y login y logout abortan el vuelo en curso, que termina con
  `session_replaced` (debate, H2 y R1). Un `401` del refresh borra la sesión, y un `409` agotado lleva al login con
  «La sesión caducó»; los dos, solo si la época no cambió.
- **Textos honestos por clase de fallo:** `mapActionError` distingue credenciales (`401`/`400` del login), límite de
  intentos del login y de guardados (`429`), red (`network_error`), API que no responde (`5xx` o `timeout`) y el
  resto. Un guardado sin confirmar (plazo o `5xx`) invita a pulsar «Guardar» otra vez: la deduplicación de ADR-008
  hace que reintentar no duplique. Seis claves nuevas en `_locales` (ES/EN) y un guardia que exige que toda clave que
  el popup pueda mostrar exista en los dos idiomas.
- **Verificación manual:** el arnés `sim/` de la fila 45, copiado a este change, con un control de modos de la API en
  el proxy (caída, `503`, `429`, colgada, lenta, y por ruta o solo para la próxima petición). Lleva capturas. El paso
  del refresh lento que rota en el servidor condiciona la fusión.

**Fuera de alcance:** cambios de API, manifiesto o despliegue; el plazo de `GET_SESSION` y el arranque del popup
(fila 45, sin cambios); temporizadores en el popup; reintentos automáticos de `LOGIN`, `LOGOUT` o `SAVE_LINK`; una
cola local de guardados pendientes; mostrar el `Retry-After` (Q4); el compare-and-set de la sesión en `storage.local`
de `extension-refresh-guard` (fila 43, aparcada; la época en memoria de D4 cubre parte de su motivo); publicar en las
tiendas.

## Precedencia (fila 35)

Solo la extensión: sin despliegue, sin `platform/*`, sin API ni datos. 35b deja la extensión fuera del alcance de
los invitados, así que este change no altera la precedencia 35a→35b→35c ni la medición de 35b. Queda como candidata
fuera de `openspec-changes.yaml`, igual que la fila 37. Aplicarlo antes de cerrar la fila 35 necesita la excepción del
owner, de la misma clase que ADR-055 §1 (Q1 del `design.md`). Precedentes: filas 44 y 45. La rama va apilada sobre
la de la fila 45 (PR #104); cuando ese PR se fusione, este irá contra `main`.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `extension/save-link`: dos requirements nuevos (plazo de las llamadas a la API en el fondo; textos de error de la
  API en el popup) y uno modificado (refresh single-flight, con su plazo y sin trabar el mutex). Los requirements de
  la fila 45 no cambian.

## Impact

- **Código:** `apps/extension/src/lib/api.ts`, `src/lib/deadline.ts` y `src/lib/transport-error.ts` (nuevos), `src/lib/messaging.ts`,
  `src/lib/message-failure.ts` (nuevo), `src/lib/popup-state.ts`, `src/background/service-worker.ts` (solo usa
  `toMessageFailure`), `public/_locales/{es,en}/messages.json` y sus specs (`deadline.spec.ts`, `api.spec.ts`,
  `message-failure.spec.ts`, `messaging.spec.ts`, `popup-state.spec.ts`, `locales.spec.ts`). `src/popup/popup.ts` no debería cambiar (D6); si cambia, solo para
  pasar el fallo a `mapActionError`. Sin cambios en `manifest.template.json`, `build/` ni la API.
- **Docs:** `docs/design-v0.2.md` §6, fila **46**. Si el owner elige Q6 = (a), una línea en ADR-072.
- **Datos, dependencias, despliegue y CI:** ninguno. Los tests nuevos entran por `extension:test`.
- **Agentes:** `frontend-dev` (etiqueta `[frontend]`). La simulación la corre el agente en el navegador interno y la
  revisa el owner.
