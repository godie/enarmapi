# enarmapi

API REST para el simulador ENARM (Rails API-only).

## Stack y rutas
- Ruby 3.3.14, Rails 8.1.4.1, MySQL 8.0, Minitest, RuboCop, Brakeman.
- `app/controllers/`, `app/models/`, `app/services/`, `lib/`, `config/routes.rb`, `db/`, `test/`, `docs/`.
- Guias operativas: `README.md`, `docs/deploy.md`, `docs/API_REFERENCE.md`, `docs/storage-r2.md`.

## Comandos
- `bin/run-ci` — Brakeman + RuboCop + suite completa de tests (equivale al CI).
- `bin/rubocop` — estilo; `bin/brakeman --no-pager --except EOLRuby` — analisis estatico.
- `bin/rails test [ruta]` — tests Minitest (requiere MySQL de test).
- `SKIP_TESTS=1 bin/run-ci` — validacion estatica sin base de datos.

## Invariantes criticos
- El proveedor de IA nunca asigna `is_correct`: la clave de respuestas se define en el contenido publicado y se valida antes de publicar.
- `rate_limit` se declara despues de `authenticate_user!` / `authenticate_admin!`.
- Las respuestas de validacion usan `:unprocessable_content` (no `:unprocessable_entity`).
- Las claves de rate limit nunca incluyen PII ni tokens en claro: solo hashes o identificadores no sensibles.
- Sin credenciales o conexion a proveedores externos, las funciones opcionales quedan desactivadas de forma segura y no rompen el request.

## Convenciones
- No crear archivos `.md` de reporte que no se hayan pedido; los reportes se entregan en el canal acordado.
- No imprimir ni versionar secretos, tokens ni valores de `.env`.
