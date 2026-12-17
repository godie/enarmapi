# Almacenamiento de archivos con Cloudflare R2

Las imágenes que sube el admin (imágenes de casos clínicos, íconos de logros)
se guardan con **Active Storage**. El disco de Render es **efímero**: cada
deploy borra los archivos. Con **Cloudflare R2** (compatible con S3, 10 GB
gratis y sin costo de descarga) las imágenes sobreviven a los deploys.

Ver `enarmapi#197`.

## Variables de entorno (exactas)

Hay que definir **las cuatro**. Si falta alguna, la app **no falla**: cae a
`:local` (disco efimero) y deja un aviso en el log.

| Variable | Qué es | Ejemplo (formato) |
|---|---|---|
| `R2_ACCESS_KEY_ID` | Access Key ID del token de R2 | `a1b2c3d4e5f6g7h8i9j0` |
| `R2_SECRET_ACCESS_KEY` | Secret Access Key del token de R2 | (cadena larga) |
| `R2_BUCKET` | Nombre del bucket | `enarm-archivos` |
| `R2_ENDPOINT` | Endpoint S3 del bucket | `https://<account_id>.r2.cloudflarestorage.com` |

La **region** es `auto` (fija en `config/storage.yml`, no se configura) y
`force_path_style` está activo porque R2 no soporta el estilo de host virtual.

> Nunca escribir estos valores en el repo. Van en las variables de entorno del
> servicio (en Render: *Environment*).

## Dónde ponerlas

- **Render** (producción): *Environment* del servicio web.
- **Local**: en `.env` (está en `.gitignore`; `.env.example` solo tiene los
  nombres).

## Cómo se eligen

`config/environments/production.rb` elige el servicio:

```
si estan las 4 variables -> config.active_storage.service = :cloudflare
si falta alguna          -> config.active_storage.service = :local  (+ aviso en el log)
```

En `development` y `test` siempre es `:local` / `:test` (disco local), para no
tocar el bucket real al hacer tests.

La lógica vive en `config/storage_service_selection.rb` (se carga con
`require_relative` desde `config/environments/production.rb`, antes de que el
autoloader de Rails esté listo).

## Crear el bucket y el token (en Cloudflare)

1. Cloudflare → **R2** → *Create bucket* (p.ej. `enarm-archivos`).
2. R2 → *Manage R2 API Tokens* → **Create API Token** → permiso
   *Object Read & Write* limitado al bucket.
3. Anotar el **Access Key ID**, el **Secret Access Key** y el **endpoint**
   (aparece como `https://<account_id>.r2.cloudflarestorage.com`).
4. Poner las cuatro variables en el servicio de Render y **redeployar**.

## Comprobar que quedó configurado

En el log del servicio debe aparecer el aviso de R2 no configurado **si falta
alguna**. Si no aparece, R2 está activo.

Para verificar que una imagen se sube a R2: subir una imagen desde el admin
(`POST /clinical_cases/:id/image`) y comprobar que aparece en el bucket.

## Notas

- La misma configuración sirve para el ícono de los logros (`enarmapi#193`).
- Los archivos ya subidos al disco local **no** se migran solos: hay que
  volver a subirlos (o copiarlos al bucket a mano).
- `config/storage.yml` no tiene valores reales: todo sale de `ENV`.
