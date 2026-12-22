# Verificación de correo y vinculación de proveedores OAuth

La vinculación de un proveedor a una cuenta existente ocurre **solo** cuando el
proveedor aporta evidencia de verificación del correo y el correo de la cuenta
ya estaba verificado en el backend. Se realiza bajo bloqueo de fila
(`with_lock`), recomprobando dentro del bloqueo el correo, el estado de
verificación y el vínculo actual; solo se emite sesión para el vínculo
confirmado. Dos peticiones competidoras no pueden vincular el mismo correo ni
emitir dos sesiones.

## Contrato por proveedor

| Proveedor | Evidencia de verificación | Sin evidencia |
|---|---|---|
| Google (`Auth::GoogleIdTokenVerificationService`) | Token de ID verificado con las claves públicas de Google, `email` no vacío y `email_verified == true` estricto (booleano) | `email_verified: false`; no auto-vincula |
| Facebook (`Auth::FacebookTokenVerificationService`) | `debug_token` confirma el alcance `email` para esta aplicación y `/me` devuelve un correo primario no vacío | `email_verified: false` y dirección sintética `<facebook_id>@facebook.local`; la cuenta se limita a `facebook_id`, sin auto-vinculación por correo |

Facebook no expone un indicador independiente de `email_verified` en `/me`; el
alcance `email` más un correo primario no vacío es la evidencia disponible.

## Recuperación de cuentas con contrasena y correo sin verificar

Un usuario registrado con contrasena cuyo correo aún no está verificado no se
vincula automáticamente al entrar por primera vez con Google o Facebook: el
servidor responde `409` con un mensaje genérico y **no** emite token.

Ruta de recuperación:

1. Solicitar restablecimiento de contrasena (`POST /users/password/forgot`).
2. Completar el restablecimiento (`POST /users/password/reset`) con el token
   recibido; además de actualizar la clave, marca `email_verified_at`.
3. Volver a iniciar sesión con el proveedor: con el correo ya verificado se
   vincula el `google_id` o `facebook_id` y se emite la sesión.

La contrasena existente conserva su validez tras la vinculación.
