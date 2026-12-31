# Despliegue (Render)

La app corre en Render (Docker + MySQL). Este documento cubre solo lo que un
despliegue **debe** hacer además de arrancar el contenedor.

## Las migraciones no corren solas (plan free)

En el plan **free de Render no hay *Pre-Deploy Command***. El entrypoint de la
imagen (`bin/docker-entrypoint`) solo corre `db:prepare` **si el Docker
Command del servicio empieza con `./bin/rails server`**:

```bash
if [ "${1}" == "./bin/rails" ] && [ "${2}" == "server" ]; then
  ./bin/rails db:prepare
fi
```

Si el servicio define un **Docker Command** propio que no arranca exactamente
así (p. ej. `bundle exec puma ...`), esa rama **no se ejecuta** y no se corre
ni `db:prepare`. Aun cuando sí corre, `db:prepare` **sí aplica migraciones
pendientes en una base existente**: el motivo por el que en Render no se
migró no es «que solo funcione con bases vacías», sino que la rama del
entrypoint no se disparó (y el proceso quedó con la cache de esquema vieja).

### Procedimiento actual (plan free)

Para un deploy que incluye una migración, **antes de nada verificar el Docker
Command del servicio en Render**: si no empieza con `./bin/rails server`,
cámbialo a ese valor (o agrega la ejecución de migraciones al arranque) para
que el entrypoint corra `db:prepare` automáticamente en cada deploy.

Mientras tanto, con el command actual:

1. **Aplicar la migración a mano**, desde una consola local contra la base de
   producción (con las variables de entorno de producción, **sin escribirlas
   en el repo ni en logs**):
   ```
   RAILS_ENV=production bin/rails db:migrate
   ```
2. **Reiniciar el servicio** justo después. El proceso que seguía corriendo
   tiene la **cache del esquema vieja**: aunque la columna ya existe en la base,
   un request puede terminar en 500 con `NoMethodError` de
   `undefined method '<columna_nueva>'`. El reinicio la recarga.
3. **Verificar** leyendo el endpoint que usa la columna nueva y confirmando
   que ya no hay 500. Si sigue fallando, revisar el Docker Command (paso 1).

> Regla práctica: **toda migración aplicada a mano ⇒ reiniciar el servicio**.
> Con el Docker Command correcto (`./bin/rails server`), `db:prepare` corre
> en el arranque y el reinicio ya es parte del deploy.

## Comprobar que una migración quedó aplicada

```
bin/rails db:migrate:status | tail
```

O, contra la base de producción, revisar `schema_migrations`:

```sql
SELECT version FROM schema_migrations ORDER BY version DESC LIMIT 5;
```

La versión más reciente debe coincidir con `ActiveRecord::Schema.define(version:)`
en `db/schema.rb`.

### Índice compuesto de mensajes no leídos (`GET /messages/unread_summary`)

Como el despliegue en Render (plan free) no ejecuta migraciones automáticamente,
**antes** de desplegar o habilitar en `enarmweb` las consultas periódicas a
`GET /messages/unread_summary` se debe aplicar y verificar el índice compuesto
`index_messages_on_receiver_id_and_read_at` sobre `messages(receiver_id, read_at)`
(migración `20261230000001_add_index_on_messages_receiver_id_and_read_at.rb`):

1. **Aplicar la migración en producción** (con las variables de entorno de producción en consola, sin escribirlas en el repo ni en logs):
   ```bash
   RAILS_ENV=production bin/rails db:migrate
   ```
2. **Reiniciar el servicio** de la API en Render si la migración se aplicó manualmente fuera del deploy.
3. **Verificar el estado de la migración**:
   ```bash
   RAILS_ENV=production bin/rails db:migrate:status | tail
   ```
   Confirmar que aparece `up` para `20261230000001`.
4. **Verificar que el índice compuesto existe en MySQL y lo usa la consulta**:
   ```sql
   SHOW INDEX FROM messages WHERE Key_name = 'index_messages_on_receiver_id_and_read_at';
   ```
   Confirmar 2 filas: `Seq_in_index = 1` en `receiver_id` y `Seq_in_index = 2` en `read_at`.

   Comprobar el plan de ejecución de `GET /messages/unread_summary`:
   ```sql
   EXPLAIN SELECT COUNT(*), COUNT(DISTINCT sender_id), MAX(created_at)
   FROM messages
   WHERE receiver_id = 1 AND read_at IS NULL;
   ```
   Confirmar que el plan usa `key = index_messages_on_receiver_id_and_read_at` (evitando barridos completos sobre `messages`).
5. **Confirmar `GET /messages/unread_summary`** (con un token válido debe responder `200` con `{ total_unread, unread_conversations_count, latest_message_at }`) y **solo entonces** habilitar/desplegar las consultas periódicas desde la web (`enarmweb`).

## Pre-Deploy Command (solo planes de pago)

En **planes de pago** Render ofrece *Settings → Deploy → Pre-Deploy Command*;
ahí se puede configurar `bin/rails db:migrate` para que corra antes del
build/deploy. **No está disponible en el plan free**, así que no es el
procedimiento actual.

## Variables de entorno

Variables clave para orígenes y autorización de host en producción:

- `APP_URL`: origen HTTPS del frontend web (por defecto `https://enarm.godieboy.com`). Se usa para Stripe Checkout, correos de recuperación y fallback de CORS. **No** se usa como host de Active Storage.
- `API_URL`: origen HTTPS de la API (por defecto `https://enarmapi.godieboy.com`). Se usa para construir URLs canónicas de blobs de Active Storage (imágenes de casos clínicos e íconos de logros) sin reflejar encabezados `Host` ni `X-Forwarded-Host`.
- `ALLOWED_HOSTS`: lista opcional de hostnames permitidos separados por coma para `config.hosts` de Rails (por ejemplo `enarmapi.godieboy.com`). Si no se define, se toma el host de `API_URL`; si tampoco está definida o es inválida, se usan por defecto `enarmapi.godieboy.com` y `enarmapi.onrender.com` (así el dominio de Render sigue funcionando sin configuración adicional). La ruta `/up` queda excluida de `HostAuthorization` para los health checks de Render.

### Proveedor de IA (BD con fallback por ENV; `enarmapi#223`)

La forma normal de configurar la IA es **Admin → IA** en el panel web, usando
`/v2/admin/ai_settings` (solo administradores). La configuración se guarda en la
tabla `ai_settings` y la credencial se cifra en reposo con una clave derivada de
`secret_key_base`, **sin variables de entorno nuevas**. Si rotas
`secret_key_base`, vuelve a ingresar la clave del proveedor.

Orden de precedencia: **BD completa → variables de entorno → 503 genérico**
(`La generacion con IA todavia no esta disponible`, sin detalles ni claves en
respuestas ni logs). Antes de desplegar esta versión, **aplica la migración
`20261222000006_create_ai_settings.rb`** en producción y reinicia el servicio.

Las variables de entorno quedan como **fallback opcional** (útil para un primer
arranque o recuperación):

| Variable | Qué define | Valores / notas |
|---|---|---|
| `AI_PROVIDER` | Proveedor activo | `google` (por defecto), `openai_compatible` (recomendado para OpenRouter), `anthropic_compatible` |
| `GOOGLE_API_KEY` | Credencial para `google` | Compatibilidad con el despliegue actual |
| `AI_API_KEY` | Credencial para `openai_compatible` / `anthropic_compatible` | Sin valor por defecto |
| `AI_BASE_URL` | URL base del proveedor compatible | OpenRouter: `https://openrouter.ai/api/v1`; Anthropic: `https://api.anthropic.com` |
| `AI_MODEL` | Modelo a usar | Por defecto `gemini-1.5-flash` / `openai/gpt-4o-mini` / `claude-3-5-haiku-latest` |

`base_url` se valida contra SSRF (HTTPS obligatorio en producción, sin hosts
privados/loopback/link-local ni IPv4-mapped) **tanto al guardar como al
conectar**, y la conexión se ancla a la IP validada. La clave es de solo
escritura: nunca se devuelve ni se registra. Cada cambio guarda quién y cuándo
lo hizo junto con los nombres de los campos modificados, nunca sus valores.
`POST /v2/admin/ai_settings/test` hace una completión mínima y devuelve
`{ ok, message }` con mensajes neutrales.

Los modelos gratuitos suelen estar limitados o ser intermitentes: hay timeouts
y hasta 2 reintentos acotados ante respuestas transitorias (429/5xx). Las
respuestas se exigen en JSON válido; si el modelo devuelve texto inválido se
responde un error genérico sin exponer el contenido. **La IA nunca marca
`is_correct`**: solo propone sugerencias en los campos de revisión; la clave
confirmada la fija el admin (#232).

## Límites de tasa

Los contadores de `rate_limit` usan `Rails.cache` (`:memory_store`), que es por
proceso. Con `WEB_CONCURRENCY=2` cada proceso mantiene su propio contador, así
que los topes configurados son aproximados: el efecto máximo puede llegar a ~2×
el límite por identificador o por IP cuando las peticiones se reparten entre
ambos procesos.

Esto es suficiente para el piloto. Cuando aumente el tráfico o antes del
lanzamiento público, la ruta de mejora prevista es guardar los contadores en la
base MySQL existente mediante una tabla con actualizaciones atómicas, sin
añadir infraestructura nueva.

Este documento no lista las claves de los servicios; ver:

- `.env.example` (plantilla general).
- `docs/storage-r2.md` (almacenamiento de archivos con Cloudflare R2).
