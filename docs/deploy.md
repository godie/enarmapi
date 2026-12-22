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

Este documento no lista las claves de los servicios; ver:

- `.env.example` (plantilla general).
- `docs/storage-r2.md` (almacenamiento de archivos con Cloudflare R2).
