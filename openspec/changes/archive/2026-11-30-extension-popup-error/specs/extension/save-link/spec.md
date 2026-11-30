## ADDED Requirements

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
