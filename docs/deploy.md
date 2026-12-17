# Despliegue (Render)

La app corre en Render (Docker + MySQL). Este documento cubre solo lo que un
despliegue **debe** hacer además de arrancar el contenedor.

## Las migraciones NO corren solas

Un deploy de Render **no** ejecuta migraciones. `docker-entrypoint` corre
`db:prepare`, y eso solo **crea** una base nueva o aplica el esquema **si la
base está vacía**; en una base que ya existe **no** aplica migraciones nuevas.

Por eso, cuando un deploy incluye una migración nueva:

**Ejecutar `bin/rails db:migrate` como comando de pre-deploy.**

- En Render: *Settings → Deploy → Pre-Deploy Command*:
  ```
  bin/rails db:migrate
  ```
- Manual (una vez, desde una consola del servicio):
  ```
  bin/rails db:migrate
  ```

### Síntoma de una migración sin aplicar

Un 500 en **producción** con un `NoMethodError` como
`undefined method '<columna_nueva>'` significa que el proceso quedó con la
**cache del esquema vieja**: la migración se aplicó a la base pero el servicio
no se reinició. Basta **reiniciar el servicio** (o hacer un deploy nuevo) para
que ActiveRecord recargue el esquema.

> Regla práctica: **cada migración aplicada a mano se reinicia el servicio**.
> Con el pre-deploy command, el reinicio es parte del mismo deploy.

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

## Variables de entorno

Este documento no lista las claves de los servicios; ver:

- `.env.example` (plantilla general).
- `docs/storage-r2.md` (almacenamiento de archivos con Cloudflare R2).
