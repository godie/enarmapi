# Enarm API

## 1. Overview

Backend Rails de la plataforma de entrenamiento médico: usuarios, especialidades, casos clínicos, preguntas, exámenes y progreso.

## 2. Requisitos y versiones

- **Ruby 3.3.14** (`.ruby-version`; misma versión en CI y en `Dockerfile`).
- **Rails 8.1.4.1** (`Gemfile.lock`).
- **MySQL 8.0** o compatible (MySQL 8.0 en CI; gema `mysql2`).
- **Bundler**; para desarrollo local basta Ruby + MySQL (no se requiere Docker Compose).

## 3. Configuración de entorno

Copiar `.env.example` a `.env` y completar los valores. `.env` está en `.gitignore`: **nunca subir claves al repositorio**.

| Variable | Uso |
|---|---|
| `DATABASE_HOST`, `DATABASE_PORT`, `DATABASE_USER`, `DATABASE_PASSWORD` | Conexión MySQL (`config/database.yml`; bases `enarmapi_development` y `enarmapi_test`). |
| `APP_URL` | Origen HTTPS del frontend (Stripe Checkout, recuperación de contraseña, CORS). |
| `API_URL` | Origen HTTPS de la API para URLs canónicas de Active Storage. |
| `ALLOWED_HOSTS`, `CORS_ORIGINS` | Listas opcionales de hosts y orígenes permitidos. |
| `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, `STRIPE_PRICE_PREMIUM_MONTHLY` | Pagos y webhook. |
| `SMTP_*`, `MAILER_FROM` | Correo de recuperación de contraseña. |
| `R2_*` | Almacenamiento en Cloudflare R2 (opcional; sin estas variables se usa disco local). |

La aplicación usa credenciales cifradas de Rails (`config/credentials.yml.enc`); en producción `RAILS_MASTER_KEY` se entrega por entorno, no en el repo. Referencia completa en `.env.example` y `docs/deploy.md`.

## 4. Puesta en marcha local

```bash
git clone https://github.com/godie/enarmapi.git enarmapi
cd enarmapi
bundle install
bin/rails db:prepare
bin/rails server
```

La API queda disponible en `http://localhost:3000`; health check en `GET /up`.

## 5. Pruebas y linter

Con MySQL de test configurado (`DATABASE_*` apuntando a `enarmapi_test`):

```bash
bin/rails db:test:prepare
bin/rails test
bin/rubocop
bin/brakeman --no-pager --except EOLRuby
```

El pipeline completo del CI se ejecuta con `bin/run-ci` (Brakeman, RuboCop y tests; cobertura mínima 80% con SimpleCov). Para ejecutarlo antes de cada commit:

```bash
git config core.hooksPath .githooks
# o con el framework Python: pip install pre-commit && pre-commit install
```

Sin MySQL para tests, `SKIP_TESTS=1 bin/run-ci` omite únicamente los tests.

## 6. Despliegue y migraciones (Render)

El despliegue corre en Render con Docker + MySQL. La guía completa está en `docs/deploy.md`. Ritual para todo deploy que incluya una migración:

1. Aplicar la migración a mano antes del deploy, con las variables de producción en la consola (sin escribirlas en el repo ni en logs): `RAILS_ENV=production bin/rails db:migrate`.
2. **Reiniciar el servicio** justo después: el proceso anterior conserva la cache de esquema vieja y puede responder 500.
3. Verificar `bin/rails db:migrate:status` y el endpoint afectado.

En el plan free de Render no hay Pre-Deploy Command: el entrypoint solo corre `db:prepare` si el Docker Command del servicio empieza con `./bin/rails server`. Verificar ese valor antes de cada deploy con migración.

## 7. Configuración de IA

El proveedor de IA se configura desde el **panel de administración (Admin → IA)**, no por variables de entorno. Los endpoints `/v2/admin/ai_settings` (consulta y actualización) y `/v2/admin/ai_settings/test` permiten elegir proveedor, URL base y modelo, probar la conexión y actualizar la credencial (solo escritura). La configuración se guarda en la base de datos; si no hay configuración completa, los endpoints de IA devuelven `503` con un mensaje genérico. Las variables `AI_*` y `GOOGLE_API_KEY` quedan solo como fallback opcional (detalle en `docs/deploy.md`).

## 8. API Documentation

This document outlines the available API endpoints for the Enarm API application.

Detailed reference (headers, status codes, examples per endpoint):

- `docs/API_REFERENCE.md`

Deployment (Render): guía de migraciones y reinicios en `docs/deploy.md`.

### Health Check

*   **GET /up**
    *   **Description:** Returns a 200 status if the application is running correctly.
    *   **Authentication:** Not required.

### Authentication

*   **POST /users/login**
    *   **Description:** Authenticates a user with email/username and password. Returns a JWT token and user info.
    *   **Parameters:** `email`, `password`.
    *   **Authentication:** Not required.

*   **POST /users/google_login**
    *   **Description:** Authenticates or creates a user using Google credentials.
    *   **Parameters:** `google_id_token` (or `id_token`).
    *   **Authentication:** Not required.

### Users & Stats

*   **GET /users**
    *   **Description:** Retrieves a list of users.
    *   **Authentication:** Admin.
*   **POST /users**
    *   **Description:** Creates a new user (Signup).
    *   **Authentication:** Not required.
*   **GET /users/:id**
    *   **Description:** Retrieves a specific user.
    *   **Authentication:** Owner or Admin.
*   **PATCH/PUT /users/:id**
    *   **Description:** Updates a specific user.
    *   **Authentication:** Owner or Admin.
*   **DELETE /users/:id**
    *   **Description:** Deletes a specific user.
    *   **Authentication:** Admin.
*   **GET /users/me/stats**
    *   **Description:** Retrieves statistics for the authenticated user (accuracy, total answers, points).
    *   **Authentication:** Required.

### Leaderboard

*   **GET /leaderboard**
    *   **Description:** Retrieves the leaderboard ranked by achievement points.
    *   **Authentication:** Required.

### Categories

*   **GET /categories**
    *   **Description:** Retrieves a list of categories.
*   **POST /categories**
    *   **Description:** Creates a new category.
    *   **Authentication:** Admin.
*   **GET /categories/:id**
    *   **Description:** Retrieves a specific category.
*   **PATCH/PUT /categories/:id**
    *   **Description:** Updates a specific category.
    *   **Authentication:** Admin.
*   **DELETE /categories/:id**
    *   **Description:** Deletes a specific category.
    *   **Authentication:** Admin.

### Clinical Cases

*   **GET /clinical_cases**
    *   **Description:** Retrieves a list of clinical cases. Optional query: `category_id` to filter by category.
*   **GET /categories/:category_id/clinical_cases**
    *   **Description:** Retrieves clinical cases for a specific category (same response as `GET /clinical_cases?category_id=:category_id`).
    *   **Authentication:** Required (player or admin).
*   **POST /clinical_cases**
    *   **Description:** Creates a new clinical case.
    *   **Authentication:** Admin.
*   **GET /clinical_cases/:id**
    *   **Description:** Retrieves a specific clinical case including its questions.
*   **PATCH/PUT /clinical_cases/:id**
    *   **Description:** Updates a specific clinical case.
    *   **Authentication:** Admin.
*   **DELETE /clinical_cases/:id**
    *   **Description:** Deletes a specific clinical case.
    *   **Authentication:** Admin.

### Questions

*   **GET /questions**
    *   **Description:** Retrieves a list of questions.
*   **POST /questions**
    *   **Description:** Creates a new question.
    *   **Authentication:** Admin.
*   **GET /questions/:id**
    *   **Description:** Retrieves a specific question with its answers.
*   **PATCH/PUT /questions/:id**
    *   **Description:** Updates a specific question.
    *   **Authentication:** Admin.
*   **DELETE /questions/:id**
    *   **Description:** Deletes a specific question.
    *   **Authentication:** Admin.

### Practice Answers

*   **POST /user_answers** (Alias: `/player_answers`)
    *   **Description:** Submits answers for questions in practice mode. Returns immediate feedback and explanations.
    *   **Request body:** `{ "user_answers": [{ "question_id": 1, "answer_id": 2 }, ...] }`
    *   **Authentication:** Required.
*   **GET /user_answers** (Alias: `/player_answers`)
    *   **Description:** Retrieves the history of answers for the authenticated user.
    *   **Authentication:** Required.

### Exams

*   **GET /exams**
    *   **Description:** Retrieves a list of available exams.
*   **POST /exams**
    *   **Description:** Creates a new exam.
    *   **Authentication:** Admin.
*   **GET /exams/:id**
    *   **Description:** Retrieves a specific exam.
*   **PATCH/PUT /exams/:id**
    *   **Description:** Updates a specific exam.
    *   **Authentication:** Admin.
*   **DELETE /exams/:id**
    *   **Description:** Deletes a specific exam.
    *   **Authentication:** Admin.

### User Exam Attempts

*   **GET /user_exams**
    *   **Description:** Retrieves the history of exams taken by the authenticated user.
*   **POST /user_exams**
    *   **Description:** Starts a new exam attempt.
    *   **Parameters:** `exam_id`.
*   **GET /user_exams/:id**
    *   **Description:** Retrieves details of a specific exam attempt, including questions.
*   **PATCH/PUT /user_exams/:id**
    *   **Description:** Submits answers for an exam and completes it.
    *   **Parameters:** `{ "answers": [{ "exam_question_id": 1, "answer_id": 2 }, ...] }`

### Achievements

*   **GET /achievements**
    *   **Description:** Retrieves a list of all available achievements.
*   **GET /users/:user_id/achievements** (Alias: `/players/:player_id/achievements`)
    *   **Description:** Retrieves achievements earned by a specific user.
    *   **Authentication:** Owner or Admin.

### Flashcards

*   **GET /flashcards**
    *   **Description:** Retrieves a list of flashcards. Optional query: `category_id` to filter by category.
    *   **Authentication:** Required.
*   **GET /flashcards/due**
    *   **Description:** Retrieves flashcards due for review for the authenticated user (spaced repetition).
    *   **Authentication:** Required.
*   **GET /flashcards/:id**
    *   **Description:** Retrieves a specific flashcard.
    *   **Authentication:** Required.
*   **POST /flashcards/:id/review**
    *   **Description:** Submits a review for a flashcard (quality rating). Updates the card’s schedule for next review.
    *   **Parameters:** `quality` (integer, typically 0–5 for spaced repetition).
    *   **Authentication:** Required.

### Specialists

*   **GET /specialists**
    *   **Description:** Retrieves the list of verified specialists (users with a verified specialist profile).
    *   **Authentication:** Required.
*   **GET /specialists/:id**
    *   **Description:** Retrieves a specific specialist and their profile (bio, specialty, enarm_score, etc.).
    *   **Authentication:** Required.

### Messages

*   **GET /messages**
    *   **Description:** Retrieves the list of users with whom the authenticated user has conversations (sent or received messages).
    *   **Authentication:** Required.
*   **GET /messages/:id**
    *   **Description:** Retrieves the message history between the authenticated user and the user with the given id. Marks messages as read for the current user.
    *   **Authentication:** Required.
*   **POST /messages**
    *   **Description:** Sends a new message to another user.
    *   **Parameters:** `message[receiver_id]`, `message[content]`.
    *   **Authentication:** Required.

### AI Integration

El proveedor activo se configura desde Admin → IA (`/v2/admin/ai_settings`); ver sección 7.

*   **POST /ai/generate_question**
    *   **Description:** Generates a new medical question using AI based on a prompt. Includes explanations for answers.
    *   **Parameters:** `prompt`.
    *   **Authentication:** Admin.
*   **POST /ai/generate_clinical_case**
    *   **Description:** Generates a new clinical case with associated questions using AI.
    *   **Parameters:** `prompt`.
    *   **Authentication:** Admin.
