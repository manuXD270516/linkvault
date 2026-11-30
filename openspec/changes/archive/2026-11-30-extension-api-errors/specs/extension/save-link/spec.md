## ADDED Requirements

### Requirement: Plazo de las llamadas a la API en el fondo

Cada operación del fondo que llama a la API (`LOGIN`, `LOGOUT`, `LIST_GROUPS`, `SAVE_LINK` y `REFRESH`) SHALL tener
un plazo de 15000 ms que cubre la operación entera, incluida la espera de un refresh y el reintento que dispare un
`401`. Al vencer el plazo, el fondo SHALL abortar de verdad los `fetch` propios de esa operación con un
`AbortSignal`, no solo dejar de esperarlos. El fallo SHALL clasificarse con un `code` estable y **sin** `status`:
`timeout` si venció el plazo, `network_error` si el `fetch` rechazó antes del plazo (sin conexión, DNS, conexión
cortada o CORS). Un fallo SHALL tratarse como de transporte solo si trae uno de esos códigos y no trae `status`. Las
respuestas HTTP con error, incluidos `429` y `5xx`, SHALL conservar su `status` y el `code` del cuerpo. El `message`
de un fallo de transporte SHALL ser un texto fijo, sin la URL, el error del navegador, una `cause` ni datos de la
petición. Una respuesta anterior al plazo SHALL ganar y no SHALL dejar temporizadores pendientes. El fondo NO SHALL
reintentar por su cuenta un `LOGIN`, `LOGOUT` o `SAVE_LINK` que falló por plazo o por red. Un `LOGOUT` que falla por
plazo o por red SHALL borrar igual la sesión guardada en la extensión. El popup NO SHALL llevar un temporizador
propio para estos mensajes.

#### Scenario: La API no contesta a tiempo

- **GIVEN** una API que acepta la conexión de `POST /api/links` y no responde
- **WHEN** el popup envía `SAVE_LINK`
- **THEN** a los 15000 ms el `fetch` SHALL quedar abortado
- **AND** el fondo SHALL responder `{ ok: false, error: { code: "timeout" } }` sin `status`

#### Scenario: Respuesta justo antes del plazo

- **GIVEN** una API que responde `201` a `POST /api/links` a los 14999 ms
- **WHEN** el popup envía `SAVE_LINK`
- **THEN** el fondo SHALL responder `ok: true` con el resultado del guardado
- **AND** no SHALL quedar ningún temporizador pendiente

#### Scenario: Red caída

- **GIVEN** un `fetch` que rechaza enseguida por un error de red
- **WHEN** el popup envía `LOGIN`
- **THEN** el fondo SHALL responder `{ ok: false, error: { code: "network_error" } }` sin `status`
- **AND** el fallo NO SHALL contener la contraseña, la URL, el texto del error del navegador ni una `cause`

#### Scenario: Error HTTP conserva su estado

- **WHEN** la API responde `429` con `{ "code": "too_many_attempts" }` a `POST /api/auth/extension/login`
- **THEN** el fondo SHALL responder un fallo con `status` `429` y `code` `too_many_attempts`

#### Scenario: Un plazo que vence no reenvía el guardado

- **GIVEN** una API que no responde a `POST /api/links`
- **WHEN** vence el plazo de un `SAVE_LINK`
- **THEN** el fondo SHALL haber enviado un único `POST /api/links`

#### Scenario: El plazo cubre la espera del refresh

- **GIVEN** un `SAVE_LINK` cuya primera petición recibe `401` a los 7000 ms y cuyo refresh no responde
- **WHEN** pasan 15000 ms desde el envío del `SAVE_LINK`
- **THEN** el fondo SHALL responder `{ ok: false, error: { code: "timeout" } }`
- **AND** NO SHALL esperar al refresh más allá de ese plazo

#### Scenario: Logout con la API caída

- **GIVEN** una sesión guardada y un `fetch` que rechaza por un error de red
- **WHEN** el popup envía `LOGOUT`
- **THEN** la sesión SHALL quedar borrada de `storage.local`
- **AND** el fondo SHALL responder un fallo con `code` `network_error`

### Requirement: Textos de error de la API en el popup

El popup SHALL elegir el texto de error de cada acción según la clase del fallo, siempre con claves de `_locales`
(ES/EN) y nunca con el `error.message` recibido. «Revisa el correo y la contraseña» (`loginError`) SHALL mostrarse
solo cuando la API responde al login con `401` o `400`. Un `timeout` o un `network_error` SHALL contar como fallo de
transporte solo si no traen `status`; con `status`, el fallo SHALL tratarse por su `status`. En el login, un `429`
SHALL mostrar un texto que pida esperar unos minutos; un `network_error`, un texto que diga que no se pudo conectar
con LinkVault; un `5xx` o un `timeout`, un mismo texto que diga que LinkVault no responde; cualquier otro fallo, un
texto genérico que no culpe a las credenciales y ofrezca entrar desde la web de LinkVault. En el guardado, un
`timeout` o un `5xx` SHALL mostrar un texto que diga que no se sabe si se guardó e invite a pulsar «Guardar» otra
vez; un `429`, un texto propio de demasiados guardados seguidos; un `network_error`, el texto de conexión. Un `401`
del guardado, o un `409` `refresh_conflict` que llega tras agotar los reintentos del refresh, SHALL llevar al login
con `sessionExpired`. Un guardado que falla con `session_replaced` SHALL dejar la vista de guardado sin mensaje. Un
logout que falla con un código distinto de `background_unavailable` SHALL seguir mostrando
el login. Cada clave que el popup pueda mostrar SHALL existir con texto no vacío en `es` y en `en`.

#### Scenario: Credenciales inválidas

- **WHEN** el login falla con `status` `401` y `code` `invalid_credentials`
- **THEN** el popup SHALL mostrar «No se pudo iniciar sesión. Revisa el correo y la contraseña.»

#### Scenario: Login con la API caída

- **WHEN** el login falla con `code` `network_error` y sin `status`
- **THEN** el popup SHALL mostrar «No se pudo conectar con LinkVault. Revisa tu conexión y vuelve a intentarlo.»
- **AND** NO SHALL mostrar «Revisa el correo y la contraseña»

#### Scenario: Login con la API en error o fuera de plazo

- **WHEN** el login falla con `status` `503`, o con `code` `timeout` y sin `status`
- **THEN** el popup SHALL mostrar «LinkVault no responde ahora. Inténtalo de nuevo en unos minutos.»
- **AND** «Entrar» SHALL volver a estar habilitado

#### Scenario: Código de transporte con estado HTTP

- **WHEN** el login falla con `{ status: 401, code: "timeout" }`
- **THEN** el popup SHALL tratarlo por su `status` y mostrar `loginError`

#### Scenario: Demasiados intentos de login

- **WHEN** el login falla con `status` `429`
- **THEN** el popup SHALL mostrar «Demasiados intentos. Espera unos minutos y vuelve a intentarlo.»
- **AND** NO SHALL mostrar «Revisa el correo y la contraseña»

#### Scenario: Otro fallo del login

- **WHEN** el login falla con `status` `403` o sin `status` ni `code`
- **THEN** el popup SHALL mostrar «No se pudo iniciar sesión desde la extensión. Inténtalo de nuevo o entra desde la
  web de LinkVault.»

#### Scenario: Guardado sin confirmar

- **WHEN** el guardado falla con `code` `timeout` sin `status`, o con `status` `502`
- **THEN** el popup SHALL mostrar «No sabemos si se guardó. Pulsa Guardar otra vez: si ya estaba, te lo diremos.»
- **AND** NO SHALL mostrar «Guardado en LinkVault»
- **AND** «Guardar» SHALL quedar habilitado

#### Scenario: Reintentar un guardado sin confirmar no duplica

- **GIVEN** un guardado cuya escritura llegó al servidor y cuya respuesta venció el plazo
- **WHEN** el usuario pulsa «Guardar» otra vez con la API respondiendo
- **THEN** el popup SHALL mostrar «Ya lo tenías guardado aquí» y la API NO SHALL crear un segundo link

#### Scenario: Guardar con la red caída

- **WHEN** el guardado falla con `code` `network_error` y sin `status`
- **THEN** el popup SHALL mostrar el texto de conexión con LinkVault y seguir en la vista de guardado

#### Scenario: Demasiados guardados seguidos

- **WHEN** el guardado falla con `status` `429`
- **THEN** el popup SHALL mostrar «Guardaste muchos links seguidos. Espera unos minutos y vuelve a intentarlo.»

#### Scenario: Sesión caducada al guardar

- **WHEN** el guardado falla con `status` `401`, o con `status` `409` y `code` `refresh_conflict`
- **THEN** el popup SHALL mostrar el login con «La sesión caducó. Vuelve a iniciar sesión.»

#### Scenario: Guardado con la sesión reemplazada

- **WHEN** el guardado falla con `code` `session_replaced` y sin `status`
- **THEN** el popup SHALL dejar la vista de guardado sin mensaje de error

#### Scenario: Logout fuera de plazo

- **WHEN** el logout falla con `code` `timeout`
- **THEN** el popup SHALL mostrar el login

#### Scenario: Claves en los dos idiomas

- **WHEN** se recorren todas las claves que `mapActionError` puede devolver
- **THEN** cada una SHALL existir con `message` no vacío en `_locales/es/messages.json` y en `_locales/en/messages.json`

## MODIFIED Requirements

### Requirement: Refresh single-flight en el cliente

La extensión SHALL garantizar como máximo un refresh in-flight a la vez (mutex en service
worker o solo desde el popup). Ante `409` `refresh_conflict` SHALL aplicar la misma política
que el SPA (`web/auth`): hasta **3** reintentos con delays equivalentes a `delaysMs` del cliente
web. NO SHALL disparar refresh concurrente desde popup y background. Cada intento de refresh SHALL
tener su propio plazo de 5000 ms, que aborta su `fetch`. Un intento que vence su plazo SHALL
reintentarse una sola vez: el reintento SHALL enviarse inmediatamente, a más tardar a los 5000 ms del
intento anterior, para llegar dentro de la ventana de 10 s de ADR-072. Un segundo vencimiento SHALL
terminar el refresh con `timeout`. El reintento por plazo NO SHALL consumir los reintentos de `409`,
ni al revés. Un plazo vencido NO SHALL contarse como `409` ni SHALL borrar la sesión. Todos los
intentos de un refresh SHALL usar el refresh token leído al empezarlo. El refresh entero SHALL
terminar a los 25000 ms como mucho: a partir de ahí NO SHALL enviar más peticiones, NO SHALL esperar
más reintentos y NO SHALL escribir la sesión. El plazo de una operación que espera el refresh NO SHALL
abortar el refresh compartido: esa operación deja de esperar y falla con `timeout`, y el refresh
sigue. Si la respuesta del refresh llega completa, el token rotado SHALL guardarse aunque ya nadie la
espere, salvo que la sesión se haya cerrado o reemplazado desde que empezó el refresh. Un logout, al
empezar, y un login, después de que la API lo acepte, SHALL abortar el refresh en curso; ese refresh
SHALL terminar con `session_replaced` sin guardar ni borrar ninguna sesión. Un `401` del refresh y el
agotamiento de los reintentos de `409` SHALL borrar la sesión guardada solo si no se cerró ni
reemplazó desde que empezó el refresh. El mutex SHALL liberarse cuando el refresh termina, con éxito,
con error, por plazo o por abort, y ningún rechazo del refresh SHALL quedar sin manejar.

#### Scenario: Un solo refresh a la vez

- **GIVEN** access próximo a caducar
- **WHEN** dos acciones dispararían refresh a la vez
- **THEN** como máximo una petición `extension/refresh` SHALL estar en vuelo

#### Scenario: Tope de reintentos 409

- **GIVEN** la API responde `409` `refresh_conflict` de forma sostenida
- **WHEN** el cliente reintenta
- **THEN** SHALL detenerse tras como máximo 3 reintentos y pedir re-login si sigue fallando

#### Scenario: Refresh que rota en el servidor y vence en el cliente

- **GIVEN** un refresh cuyo servidor rota el token y cuya respuesta tarda más de 5000 ms
- **WHEN** vence el plazo del intento
- **THEN** el cliente SHALL enviar el reintento inmediatamente, con el mismo refresh token
- **AND** SHALL guardar el token que devuelve ese reintento, sin que la API revoque la sesión

#### Scenario: Dos vencimientos seguidos

- **GIVEN** una API que no responde al refresh
- **WHEN** vencen los dos intentos
- **THEN** el refresh SHALL terminar con `timeout` tras 2 peticiones y la sesión guardada SHALL seguir igual
- **AND** el siguiente refresh SHALL enviar una petición nueva

#### Scenario: Plazo y conflictos en el mismo refresh

- **GIVEN** una API que no responde al primer intento, responde `409` `refresh_conflict` a los tres siguientes y
  después rota
- **WHEN** el cliente refresca
- **THEN** el refresh SHALL terminar con éxito tras 5 peticiones

#### Scenario: Fin duro del refresh

- **GIVEN** un refresh que llega a los 25000 ms durante un intento o durante la espera entre dos `409`
- **WHEN** pasan 40000 ms desde su inicio
- **THEN** NO SHALL haberse enviado ninguna petición de refresh después de los 25000 ms
- **AND** la sesión NO SHALL haberse escrito después de los 25000 ms y el mutex SHALL estar libre

#### Scenario: El refresh tardío se guarda

- **GIVEN** un `SAVE_LINK` que espera un refresh y vence su plazo antes de que el refresh responda
- **WHEN** la respuesta del refresh llega completa después, sin logout ni login entre medio
- **THEN** el token rotado SHALL quedar guardado en `storage.local`

#### Scenario: Logout durante un refresh

- **GIVEN** un refresh en vuelo
- **WHEN** el usuario cierra sesión
- **THEN** el refresh SHALL quedar abortado y terminar con `session_replaced`
- **AND** la sesión NO SHALL volver a guardarse

#### Scenario: Login de otra cuenta durante un refresh

- **GIVEN** un refresh en vuelo de la cuenta A
- **WHEN** el usuario inicia sesión con la cuenta B y la API lo acepta
- **THEN** el refresh de A SHALL quedar abortado sin enviar nunca el refresh token de B
- **AND** la sesión guardada SHALL seguir siendo la de B, aunque el refresh de A agote sus reintentos de `409`
- **AND** un refresh pedido después del login SHALL enviar una petición nueva

#### Scenario: Login fallido durante un refresh

- **GIVEN** un refresh en vuelo
- **WHEN** un login falla con `401`
- **THEN** el refresh SHALL seguir y guardar su resultado

#### Scenario: Refresh rechazado

- **WHEN** la API responde `401` `invalid_refresh` al refresh, sin logout ni login entre medio
- **THEN** la sesión guardada SHALL quedar borrada
