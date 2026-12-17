# Almacenamiento de archivos con Cloudflare R2

Las imágenes que sube el admin (imágenes de casos clínicos, íconos de logros)
se guardan con **Active Storage**. El disco de Render es **efímero**: cada
deploy borra los archivos. Con **Cloudflare R2** (compatible con S3, 10 GB
gratis y sin costo de descarga) las imágenes sobreviven a los deploys.

Ver `enarmapi#197`.

## Variables de entorno (exactas)

Hay que definir **las cuatro** y `R2_ENDPOINT` debe ser una URL **https**.
Si falta alguna o el endpoint no es válido, la app **no falla**: cae a `:local`
(disco efímero) y deja un aviso en el log (que nombra variables, nunca valores).

| Variable | Qué es | Ejemplo (solo formato) |
|---|---|---|
| `R2_ACCESS_KEY_ID` | Access Key ID del token de R2 | `<access-key-id>` |
| `R2_SECRET_ACCESS_KEY` | Secret Access Key del token de R2 | `<secret-access-key>` |
| `R2_BUCKET` | Nombre del bucket | `<bucket-name>` |
| `R2_ENDPOINT` | Endpoint S3 del bucket | `https://<account_id>.r2.cloudflarestorage.com` |

La **region** es `auto` (fija en `config/storage.yml`, no se configura) y
`force_path_style` está activo porque R2 no soporta el estilo de host virtual.
Los valores se serializan como strings al leer `storage.yml`, para que un
nombre como `true` o `null` no sea reinterpretado por YAML.

> Nunca escribir estos valores en el repo ni en la documentación. Van en las
> variables de entorno del servicio (en Render: *Environment*). Todos los
> ejemplos de acá son placeholders.

## Dónde ponerlas

- **Render** (producción): *Environment* del servicio web.
- **Local**: en `.env` (está en `.gitignore`; `.env.example` solo tiene los
  nombres).

## Cómo se eligen

`config/environments/production.rb` elige el servicio:

```
si estan las 4 variables y el endpoint es https -> config.active_storage.service = :cloudflare
si falta alguna o el endpoint es invalido   -> config.active_storage.service = :local  (+ aviso en el log)
```

En `development` y `test` siempre es `:local` / `:test` (disco local), para no
tocar el bucket real al hacer tests.

La lógica vive en `config/storage_service_selection.rb` (se carga con
`require_relative` desde `config/environments/production.rb`, antes de que el
autoloader de Rails esté listo).

## Compatibilidad de checksums

Rails envía `Content-MD5` en cada PUT, y el SDK de AWS agrega por defecto
(`when_supported`) `x-amz-checksum-crc32` y `x-amz-sdk-checksum-algorithm`.
**R2 rechaza esa combinación.** El servicio `cloudflare` fija
`request_checksum_calculation: when_required` y
`response_checksum_validation: when_required` **solo para R2**, con lo que el
PUT conserva el MD5 y no lleva los headers extra. No afecta a otros clientes S3.

Hay un test de transporte que verifica estos headers en
`test/config/storage_service_selection_test.rb`.

## Crear el bucket y el token (en Cloudflare)

1. Cloudflare → **R2** → *Create bucket* (p.ej. `<bucket-name>`).
   **No habilitar acceso público**: el bucket es privado y las lecturas van
   por URLs prefirmadas de Rails (ver smoke test).
2. R2 → *Manage R2 API Tokens* → **Create API Token** → permiso
   *Object Read & Write* limitado al bucket.
3. Anotar el **Access Key ID**, el **Secret Access Key** y el **endpoint**
   (aparece como `https://<account_id>.r2.cloudflarestorage.com`).
4. Poner las cuatro variables en el servicio de Render y **redeployar**.

## Smoke test en staging (OBLIGATORIO antes de habilitar en producción)

Arrancar no prueba una subida. Con las cuatro variables ya configuradas en un
entorno de **staging con un bucket privado**:

1. Subir una imagen desde el admin: `POST /clinical_cases/:id/image` (o el
   ícono de un logro, `enarmapi#193`).
2. Verificar que el objeto aparece **en el bucket** (por clave).
3. **Leer la imagen por la API**: pedir el caso (`GET /clinical_cases/:id`) para
   obtener `image_url`, y hacer `GET` a esa URL. La API devuelve una
   **redirección** (HTTP 302) a una URL **prefirmada de ~5 minutos** del bucket
   privado; seguir la redirección y confirmar que los bytes llegan (HTTP 200,
   `Content-Type` de imagen).
4. Repetir con una imagen grande (cerca del límite de 5 MB) y con una
   descarga parcial si la API la usa, para cubrir también los requests de
   `download_chunk` (el SDK agrega checksums distintos en esos casos).

Si cualquiera de los pasos falla, **no activar R2 en producción**: bajar las
variables para volver a `:local` mientras se corrige.

## Migrar los archivos que ya están en el disco local

Copiar los objetos al bucket **no alcanza**: cada `ActiveStorage::Blob` guarda
el servicio donde vive en `service_name` (= `local`), y seguirá leyendo del
disco efímero aunque el archivo esté en R2. Además, **perder el disco de
origen** (un redeploy) antes de migrar significa perder los archivos.

El orden importa. El endpoint actual (`POST /clinical_cases/:id/image`, íconos
de logro) escribe en el **servicio por defecto**: si se resube antes de activar
R2, vuelve a escribir en el disco efímero, no en el bucket.

### (a) ANTES del redeploy: respaldo / exportación verificada

Con la app todavía en `:local` y **antes de perder el disco**:

1. Hacer un **backup de los bytes** (copia del directorio `storage/` o de los
   objetos por `key`) **y de las filas** de `active_storage_blobs` y
   `active_storage_attachments` (volcado/SQL).
2. Verificar el backup: que cada `key` tenga su archivo y que el checksum
   coincida. Probar una lectura desde el backup.
3. **Conservar el backup hasta haber verificado las lecturas** con R2 activo:
   reemplazar un attachment puede purgar el archivo anterior.

### (b) DESPUÉS de activar R2 (y validar en staging): resubir o copiar

Activar R2 solo tras el smoke test de staging. Recién ahí:

- **Opción simple (recomendada): volver a subir cada imagen** por la api, ahora
  con R2 como servicio por defecto. Active Storage crea un blob nuevo con
  `service_name = cloudflare` y borra el viejo. **No borrar el backup hasta
  verificar las lecturas**: ese reemplazo puede purgar el attachment anterior.
- **Opción con copia (avanzada, requiere verificación)**: respaldar bytes **y
  filas** (paso a); para cada blob `service_name = local`, copiar el objeto al
  bucket **usando la misma `key`**; verificar la copia **por `key`** descargándola
  desde R2 y comparando el checksum con el del blob local (integridad); cambiar
  `service_name` a `cloudflare` **solo cuando el entorno de destino pueda
  resolver `ActiveStorage::Blob.services.fetch(:cloudflare)` y leer el objeto**
  (p. ej. `blob.update!(service_name: "cloudflare")` después de esa prueba).
  Hacerlo en transacciones pequeñas.

En ambos casos, **verificar leyendo por la API y siguiendo la redirección**
antes de dar por migrado un lote. Activar R2 en producción **solo después** de
validar todo en staging.

## Notas

- La misma configuración sirve para el ícono de los logros (`enarmapi#193`).
- `config/storage.yml` no tiene valores reales: todo sale de `ENV` y se
  serializa como string.
