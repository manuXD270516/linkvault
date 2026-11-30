# extension/save-link Specification

## Purpose

Permite guardar la URL de la pestaña activa en LinkVault desde una extensión Chromium MV3,
con login propio y sin scrapear el DOM de la bolsa.

## Requirements

### Requirement: Guardar URL de la pestaña activa

La extensión SHALL obtener la URL de la pestaña activa del navegador y SHALL llamar a
`POST /api/links` con `{ url }` o `{ url, groupId }` usando el access token de la sesión de
extensión. El destino por defecto SHALL ser **lista privada** (sin `groupId`). Un único CTA
primario «Guardar» SHALL disparar el guardado con el destino actual (privado salvo que el
usuario haya elegido un grupo). Ante `201`, SHALL mostrar si el link es nuevo o
`already_there` / ya en otros grupos según el cuerpo de respuesta existente, **sin** afirmar
que el preview enriquecido está listo (el enrichment puede degradar, p. ej. LinkedIn). Ante
error de red o `4xx`/`5xx`, SHALL mostrar un mensaje de error sin inventar éxito.

#### Scenario: Un click guarda en privado

- **GIVEN** una sesión de extensión válida y una pestaña con URL `https://www.linkedin.com/jobs/view/123`
- **WHEN** el usuario pulsa el CTA «Guardar» sin haber cambiado el destino
- **THEN** la extensión SHALL enviar `POST /api/links` con esa `url` y sin `groupId`
- **AND** ante `201` SHALL indicar que el link quedó guardado (sin prometer JobPreview rico)

#### Scenario: Guardar en un grupo

- **GIVEN** una sesión válida y al menos un grupo del que el usuario es miembro
- **WHEN** el usuario elige un grupo y pulsa «Guardar»
- **THEN** la petición SHALL incluir ese `groupId`
- **AND** ante `201` con `shared` `already_there` SHALL indicarlo de forma distinta a un alta nueva

#### Scenario: Sin sesión

- **GIVEN** no hay sesión de extensión
- **WHEN** el usuario intenta guardar
- **THEN** la extensión NO SHALL llamar a `POST /api/links`
- **AND** SHALL pedir login

### Requirement: Popup mínimo y permisos

La extensión SHALL usar Manifest V3. SHALL solicitar solo los permisos necesarios para leer la
URL de la pestaña activa y hablar con el origen de la API configurado. NO SHALL inyectar content
scripts que lean el DOM de portales de empleo en esta versión. El popup SHALL permitir login,
logout, ver la URL candidata, destino por defecto privado con selector opcional de grupo, y el
CTA de guardado. Todas las llamadas a `/api/auth/extension/*` SHALL enviar
`X-Requested-With: linkvault`.

#### Scenario: Sin content script de scraping

- **WHEN** se inspecciona el empaquetado de la extensión v1
- **THEN** NO SHALL haber content script que extraiga título/empresa/salario del DOM de la bolsa

### Requirement: Lista de grupos para el selector

La extensión SHALL listar los grupos del usuario autenticado vía la API de membresía existente
para el selector de destino. Si la lista está vacía, SHALL ofrecer solo destino privado.

#### Scenario: Selector con grupos

- **GIVEN** sesión válida y al menos un grupo
- **WHEN** el usuario abre el selector de destino
- **THEN** la extensión SHALL mostrar esos grupos como destinos además de privado

#### Scenario: Sin grupos

- **GIVEN** sesión válida y cero grupos
- **WHEN** abre el selector
- **THEN** SHALL ofrecer solo destino privado

### Requirement: Configuración del origen API

La extensión SHALL usar un origen base de API configurable en desarrollo (p. ej. empaquetado
unpacked apuntando a `http://localhost:<port>`). En builds de producción SHALL apuntar al origen
documentado de la API de LinkVault. NO SHALL hardcodear secrets.

#### Scenario: Dev apunta a local

- **GIVEN** la extensión cargada unpacked en modo desarrollo
- **WHEN** el usuario guarda un link
- **THEN** la petición SHALL ir al origen local documentado en `platform/local-environment`

### Requirement: Refresh single-flight en el cliente

La extensión SHALL garantizar como máximo un refresh in-flight a la vez (mutex en service
worker o solo desde el popup). Ante `409` `refresh_conflict` SHALL aplicar la misma política
que el SPA (`web/auth`): hasta **3** reintentos con delays equivalentes a `delaysMs` del cliente
web. NO SHALL disparar refresh concurrente desde popup y background.

#### Scenario: Un solo refresh a la vez

- **GIVEN** access próximo a caducar
- **WHEN** dos acciones dispararían refresh a la vez
- **THEN** como máximo una petición `extension/refresh` SHALL estar en vuelo

#### Scenario: Tope de reintentos 409

- **GIVEN** la API responde `409` `refresh_conflict` de forma sostenida
- **WHEN** el cliente reintenta
- **THEN** SHALL detenerse tras como máximo 3 reintentos y pedir re-login si sigue fallando

### Requirement: Mensajería del popup con el fondo normalizada

El puente del popup hacia el fondo (`runtime.sendMessage`) NO SHALL rechazar. Si `sendMessage` rechaza, si la API
WebExtension no está disponible o si la respuesta no es un `ExtensionMessageResult` válido (`undefined`, `null`, `ok`
no booleano, `ok: false` sin `error.message` de tipo string), el puente SHALL devolver `{ ok: false, error: { code:
"background_unavailable", message } }`. El `message` SHALL ser un texto fijo: NO SHALL contener el error del
navegador ni ningún dato del mensaje enviado (en particular, la contraseña de un `LOGIN`). Una respuesta válida del
fondo SHALL pasar sin cambios, salvo un `status` que no sea número o un `code` que no sea string, que SHALL
descartarse. Un intento de `GET_SESSION` que no reciba respuesta en 2000 ms SHALL contar como
`background_unavailable`. Una respuesta anterior al plazo SHALL ganar y no SHALL dejar temporizadores pendientes. Los
mensajes que llaman a la API NO SHALL llevar plazo en el popup.

#### Scenario: El fondo no existe

- **GIVEN** ningún listener del fondo registrado
- **WHEN** el popup envía `GET_SESSION` y `sendMessage` rechaza con «Receiving end does not exist»
- **THEN** el puente SHALL resolver `{ ok: false, error: { code: "background_unavailable" } }` sin rechazar

#### Scenario: El fondo contesta sin respuesta

- **WHEN** `sendMessage` resuelve `undefined` o un objeto sin `ok` booleano
- **THEN** el puente SHALL resolver un resultado con `error.code` `background_unavailable`

#### Scenario: Error del fondo válido pasa intacto

- **WHEN** el fondo responde `{ ok: false, error: { status: 401, code: "unauthorized", message: "Unauthorized" } }`
- **THEN** el puente SHALL devolver ese mismo resultado, con `status` y `code` sin cambios

#### Scenario: Campos de tipo inválido se descartan

- **WHEN** el fondo responde `{ ok: false, error: { status: "401", code: 7, message: "x" } }`
- **THEN** el puente SHALL devolver un fallo con `message` y sin `status` ni `code`

#### Scenario: El error no expone credenciales

- **GIVEN** `sendMessage` rechaza con un error cuyo texto contiene el mensaje enviado
- **WHEN** el popup envía `LOGIN` con un correo y una contraseña
- **THEN** el resultado normalizado NO SHALL contener la contraseña ni el texto del error del navegador

#### Scenario: Respuesta justo antes del plazo

- **GIVEN** un fondo que responde a `GET_SESSION` a los 1999 ms
- **WHEN** el popup espera la sesión
- **THEN** el intento SHALL resolver con la respuesta del fondo y no SHALL quedar ningún temporizador pendiente

#### Scenario: Respuesta después del plazo

- **GIVEN** un fondo que responde a `GET_SESSION` a los 2100 ms
- **WHEN** pasan 2000 ms desde el envío
- **THEN** el intento SHALL resolver con `error.code` `background_unavailable`

### Requirement: Arranque del popup sin fondo disponible

Al abrirse, el popup SHALL pedir la sesión al fondo con hasta 3 intentos, esperando 300 ms y 700 ms entre ellos.
SHALL reintentar solo si el resultado es `background_unavailable`. Solo un `GET_SESSION` con `ok: true` y sin sesión
SHALL mostrar el login. Si se agotan los intentos, si el fondo responde `ok: false` o si responde `ok: true` con una
sesión malformada, el popup SHALL mostrar un estado «fondo no disponible», distinto del login. Ese estado SHALL
llevar un texto traducido (ES/EN) que sugiera reintentar, reiniciar el navegador o guardar desde la web de LinkVault,
y un botón «Reintentar». El botón SHALL repetir la misma secuencia acotada una vez por pulsación y SHALL deshabilitarse
de forma síncrona al pulsarlo. Dos ejecuciones concurrentes de la secuencia SHALL compartir una sola, con como máximo
3 `GET_SESSION`. El popup NO SHALL reintentar por su cuenta después del último intento. El indicador de carga SHALL
apagarse en cuanto se muestra la vista que corresponde, sin esperar a la lista de grupos, y el popup NO SHALL quedar
sin ninguna vista visible.

#### Scenario: El fondo despierta durante los reintentos

- **GIVEN** un fondo que registra su listener 600 ms después de abrir el popup y tiene una sesión guardada
- **WHEN** el popup arranca
- **THEN** SHALL mostrar la vista de guardado sin pasar por el estado de error

#### Scenario: El fondo no responde nunca

- **GIVEN** un fondo que no carga
- **WHEN** el popup arranca
- **THEN** tras 3 intentos SHALL mostrar el texto «La extensión no responde» y el botón «Reintentar»
- **AND** NO SHALL mostrar el formulario de login
- **AND** el indicador de carga SHALL quedar oculto

#### Scenario: El fondo queda colgado

- **GIVEN** un fondo que acepta `GET_SESSION` y no responde nunca
- **WHEN** el popup arranca
- **THEN** tras unos 7 s (3 plazos de 2000 ms y las dos esperas) SHALL mostrar el estado «fondo no disponible»

#### Scenario: Fallo del fondo al leer la sesión

- **WHEN** `GET_SESSION` responde `{ ok: false, error: { message: "Unknown error" } }`
- **THEN** el popup SHALL mostrar el estado «fondo no disponible» y no el login

#### Scenario: Sesión malformada

- **WHEN** `GET_SESSION` responde `{ ok: true, data: "x" }`
- **THEN** el popup SHALL mostrar el estado «fondo no disponible» tras un solo intento

#### Scenario: Sin sesión de verdad

- **WHEN** `GET_SESSION` responde `{ ok: true, data: null }`
- **THEN** el popup SHALL mostrar el login sin reintentar

#### Scenario: Reintentar es acotado

- **GIVEN** el estado «fondo no disponible» y un fondo que sigue sin cargar
- **WHEN** el usuario pulsa «Reintentar» una vez
- **THEN** el popup SHALL hacer como máximo 3 intentos de `GET_SESSION` y volver al estado «fondo no disponible»
- **AND** NO SHALL enviar más mensajes hasta otra pulsación

#### Scenario: Doble clic en Reintentar

- **GIVEN** el estado «fondo no disponible»
- **WHEN** el usuario pulsa «Reintentar» dos veces seguidas
- **THEN** el popup SHALL correr una sola secuencia, con como máximo 3 `GET_SESSION`

#### Scenario: El indicador no espera a los grupos

- **GIVEN** una sesión guardada y un `LIST_GROUPS` que tarda
- **WHEN** el popup arranca
- **THEN** SHALL mostrar la vista de guardado con «Lista privada» y el indicador de carga oculto antes de que lleguen
  los grupos

#### Scenario: Textos en los dos idiomas

- **WHEN** se comparan `_locales/es/messages.json` y `_locales/en/messages.json`
- **THEN** SHALL tener el mismo conjunto de claves, todas con `message` no vacío, incluidas las del estado de error

### Requirement: Acciones del popup sin fondo disponible

Si el fondo no responde durante el login, el logout o el guardado, el popup SHALL mostrar un error visible en la
vista de esa acción, en lugar de quedar colgado, en blanco o mostrando un éxito. Los textos de error SHALL salir solo
de `_locales`: el popup NO SHALL mostrar nunca un `error.message` recibido. Un logout con `background_unavailable`
SHALL mantener la vista de guardado con un error, porque la sesión sigue guardada. Un logout cuyo fondo responde
`ok: false` por otro motivo SHALL mostrar el login, porque el fondo borra la sesión igual. El popup NO SHALL reenviar
por su cuenta un `LOGIN`, `LOGOUT` o `SAVE_LINK`. «Entrar» SHALL quedar deshabilitado mientras el login está en
curso. En todos los casos el indicador de carga SHALL apagarse, «Entrar» SHALL volver a estar habilitado, «Guardar»
SHALL volver a estar habilitado si hay una URL guardable, y ninguna promesa del popup SHALL terminar sin manejar.

#### Scenario: Login sin fondo

- **GIVEN** el login visible y el fondo caído
- **WHEN** el usuario pulsa «Entrar»
- **THEN** el popup SHALL mostrar «La extensión no responde» en el error del login
- **AND** NO SHALL mostrar «Revisa el correo y la contraseña»
- **AND** «Entrar» SHALL volver a estar habilitado

#### Scenario: Guardar sin fondo

- **GIVEN** la vista de guardado con una URL `https` y el fondo caído
- **WHEN** el usuario pulsa «Guardar»
- **THEN** el popup SHALL mostrar el error de fondo no disponible y NO SHALL mostrar «Guardado en LinkVault»
- **AND** «Guardar» SHALL quedar habilitado y el indicador de carga oculto

#### Scenario: Logout sin fondo

- **GIVEN** la vista de guardado y el fondo caído
- **WHEN** el usuario pulsa «Cerrar sesión»
- **THEN** el popup SHALL seguir en la vista de guardado con el texto «No se pudo cerrar la sesión»
- **AND** NO SHALL mostrar el login

#### Scenario: Logout con la API caída

- **WHEN** el fondo responde al `LOGOUT` con `ok: false` por un error de la API
- **THEN** el popup SHALL mostrar el login

#### Scenario: Sin mensajes crudos

- **WHEN** el fondo responde a `SAVE_LINK` con `{ ok: false, error: { message: "upstream detail" } }`
- **THEN** el popup SHALL mostrar el texto `saveError` de `_locales` y NO SHALL mostrar «upstream detail»
