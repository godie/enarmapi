# Enarm API Reference

## Base URL

- Local: `http://localhost:3000`

## Common Headers

- `Content-Type: application/json` for `POST`, `PATCH`, and `PUT` with JSON body.
- `Authorization: Bearer <JWT>` for protected endpoints.

Example:

```http
Authorization: Bearer eyJhbGciOiJIUzI1NiJ9...
Content-Type: application/json
```

## Authentication and Users

### POST `/users/login`
- Purpose: Login with email/username + password.
- Required headers: `Content-Type: application/json`
- Status codes: `200`, `401`
- Example response (`200`):
```json
{
  "id": 12,
  "name": "Ana",
  "email": "ana@example.com",
  "username": "ana",
  "role": "player",
  "preferences": {},
  "token": "jwt-token"
}
```

### POST `/users/google_login`
- Purpose: Login/signup with Google identity.
- Required headers: `Content-Type: application/json`
- Body: `google_id_token` (or `id_token`). The Google id is read from the verified token, not from the body.
- Status codes: `200`, `201`, `422`
- Example response (`201`):
```json
{
  "id": 15,
  "name": "Google User",
  "email": "google.user@example.com",
  "username": null,
  "role": "player",
  "preferences": {},
  "token": "jwt-token"
}
```

### POST `/users/facebook_login`
- Purpose: Login/signup with Facebook identity.
- Required headers: `Content-Type: application/json`
- Body: `facebook_access_token`. The Facebook id is read from the verified token, not from the body.
- Status codes: `200`, `201`, `422`
- Example response (`200`):
```json
{
  "id": 9,
  "name": "FB User",
  "email": "fb.user@example.com",
  "username": "fbuser",
  "role": "player",
  "preferences": {},
  "token": "jwt-token"
}
```

### GET `/users`
- Purpose: List users (admin only).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`, `403`
- Example response (`200`):
```json
[
  { "id": 1, "email": "admin@example.com", "role": "admin" },
  { "id": 2, "email": "player@example.com", "role": "player" }
]
```

### POST `/users`
- Purpose: Register a new user.
- Required headers: `Content-Type: application/json`
- Body: `email`, `password`, `password_confirmation`, `name`, `username`, `preferences`
- Status codes: `201`, `409` (email already registered), `422`, `400`
- Example response (`201`):
```json
{
  "id": 22,
  "name": "Nuevo Usuario",
  "email": "nuevo@example.com",
  "username": "nuevo",
  "role": "player",
  "preferences": {},
  "token": "jwt-token"
}
```

### GET `/users/:id`
- Purpose: Get user profile (owner/admin).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`, `404`
- Example response (`200`):
```json
{
  "id": 22,
  "name": "Nuevo Usuario",
  "email": "nuevo@example.com",
  "username": "nuevo",
  "role": "player",
  "preferences": {},
  "token": "jwt-token"
}
```

### PUT/PATCH `/users/:id`
- Purpose: Update user profile (owner/admin).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Body: `name`, `username`, `email`, `password`, `password_confirmation`, `preferences`
- Status codes: `200`, `401`, `404`, `422`
- Example response (`200`):
```json
{
  "id": 22,
  "name": "Nuevo Nombre",
  "email": "nuevo@example.com",
  "username": "nuevo",
  "role": "player",
  "preferences": {},
  "token": "jwt-token"
}
```

### DELETE `/users/:id`
- Purpose: Delete user (admin only).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `204`, `401`, `403`, `404`
- Example response (`204`): no body.

### GET `/users/me/stats`
- Purpose: Get current user stats.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
{
  "total_answers": 120,
  "correct_answers": 89,
  "incorrect_answers": 31,
  "accuracy_percentage": 74.17,
  "questions_answered": 90,
  "last_activity": "2026-02-28T15:41:00Z",
  "total_points": 350
}
```

### GET `/users/me/contributions`
- Purpose: Get clinical cases created by current user.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- `rejection_reason` lleva el motivo cuando la contribución fue rechazada (si no, `null`).
- Example response (`200`):
```json
{
  "contributions": [
    { "id": 4, "name": "Caso clínico 1", "status": "pending", "category_name": "Cardiología", "rejection_reason": null, "created_at": "2026-01-01T00:00:00.000Z" }
  ]
}
```

### Moderación de casos clínicos (admin)

- `GET /clinical_cases` y `GET /clinical_cases/:id` incluyen, **solo para admin**, **`author`** (`{ "id": <id>, "name": <name|null>, "username": <username> }` o `null` si el caso no tiene autor) y **`moderation_notes`**. Para un jugador esas claves **se omiten** (privacidad: no ve quién propuso cada caso). `GET /clinical_cases` también incluye `questions_count` para todos.
- Campos nuevos: **`moderation_notes`** (texto, libre, opcional; solo admin) y **`rejection_reason`** (texto; se expone al autor vía `/users/me/contributions`).
- `PATCH /clinical_cases/:id` con `status: "rejected"` **exige `rejection_reason`** (si falta → `422`, el estado no cambia). `moderation_notes` es opcional. Solo admin.
- Los casos rechazados antes de este campo (motivo `null`) se pueden seguir editando sin exigir el motivo.

## Legacy Player Aliases

- `POST /players/login` -> same as `/users/login`
- `POST /players/google_login` -> same as `/users/google_login`
- `POST /players/facebook_login` -> same as `/users/facebook_login`
- `GET /players/:player_id/achievements` -> same data contract as `/users/:user_id/achievements`

## Categories

### GET `/categories`
- Purpose: List categories.
- Required headers: none
- Status codes: `200`
- Example response (`200`):
```json
[
  { "id": 1, "name": "Cardiología", "description": "..." }
]
```

### POST `/categories`
- Purpose: Create category (admin only).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- **Requiere `current_password`** (la contraseña del admin autenticado), ver abajo.
- Status codes: `201`, `401`, `403`, `422`, `400`
- Example response (`201`):
```json
{ "id": 8, "name": "Neurología", "description": "..." }
```

### GET `/categories/:id`
- Purpose: Get category detail.
- Required headers: none
- Status codes: `200`, `404`
- Example response (`200`):
```json
{ "id": 1, "name": "Cardiología", "description": "..." }
```

### PUT/PATCH `/categories/:id`
- Purpose: Update category (admin only).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- **Requiere `current_password`** (la contraseña del admin autenticado), ver abajo.
- Status codes: `200`, `401`, `403`, `404`, `422`
- Example response (`200`):
```json
{ "id": 1, "name": "Cardiología", "description": "Actualizada" }
```

### DELETE `/categories/:id`
- Purpose: Delete a category (admin).
- Required headers: `Authorization: Bearer <JWT>`
- **Requiere `current_password`** (la contraseña del admin autenticado), ver abajo.
- Status codes: `204` (deleted), `401`, `403` (not admin / password incorrecta), `404` (unknown), `409` (category has associated clinical cases, questions, exams or flashcards)
- Blocked response (`409`): `{ "error": "La especialidad tiene contenido asociado; no se puede eliminar" }`

### Confirmación de contraseña (`current_password`)

Crear, modificar o borrar una especialidad es excepcional, así que `POST`, `PUT/PATCH` y `DELETE /categories` exigen la contraseña del admin autenticado:

- Se puede mandar **en el body** (`current_password`) o **dentro de `category`** (`category.current_password`).
- Sin `current_password` → `401` `{ "error": "Se requiere current_password" }`.
- Con `current_password` incorrecta → `403` `{ "error": "current_password incorrecta" }`.
- `GET /categories` y `GET /categories/:id` **no** lo requieren.

```json
{ "category": { "name": "Cardiología" }, "current_password": "****" }
```

## Clinical Cases

### GET `/clinical_cases`
- Purpose: List clinical cases, paginated, with optional filters by `category_id` and name search (`q`).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
{
  "current_page": 1,
  "per_page": 30,
  "total_entries": 120,
  "clinical_cases": [{ "id": 10, "name": "Caso 10", "status": "approved" }]
}
```

Optional query params:

- `page`: page number
- `category_id`: filter by specialty/category
- `q`: case-insensitive match against clinical case name

### GET `/categories/:category_id/clinical_cases`
- Purpose: List clinical cases for a category.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`): same shape as `/clinical_cases`.

### GET `/clinical_cases/:id`
- Purpose: Get one clinical case with nested questions/answers.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`, `404`
- Example response (`200`):
```json
{
  "id": 10,
  "name": "Caso 10",
  "questions": [
    {
      "id": 88,
      "text": "Pregunta",
      "answers": [{ "id": 301, "text": "Respuesta A", "is_correct": false }]
    }
  ]
}
```

### POST `/clinical_cases`
- Purpose: Create clinical case (authenticated user; non-admin is forced to `pending`).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `201`, `401`, `422`, `400`
- Example response (`201`):
```json
{
  "id": 101,
  "name": "clinical_case_a1b2",
  "status": "pending",
  "category_id": 2
}
```

Image validation rules (when uploading image):

- Allowed MIME types: `image/png`, `image/jpeg`
- Max size: `5 MB`
- Validation errors are returned as `422` in `image` field.

### PUT/PATCH `/clinical_cases/:id`
- Purpose: Update clinical case (admin only).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `200`, `401`, `403`, `404`, `422`
- Example response (`200`):
```json
{ "id": 101, "name": "Caso actualizado", "status": "approved" }
```

Image validation rules for update are the same as create:

- Allowed MIME types: `image/png`, `image/jpeg`
- Max size: `5 MB`

### DELETE `/clinical_cases/:id`
- Purpose: Delete clinical case (admin only).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `204`, `401`, `403`, `404`
- Example response (`204`): no body.

## Questions

### GET `/questions`
- Purpose: List questions, paginated, optionally filtered by `clinical_case_id` or `category_id` (admin only).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`, `403`, `404`
- Example response (`200`):
```json
{
  "current_page": 1,
  "per_page": 30,
  "total_entries": 200,
  "questions": [
    {
      "id": 55,
      "text": "Pregunta",
      "clinical_case_id": 98,
      "answers": [{ "id": 1, "text": "A", "is_correct": false }]
    }
  ]
}
```

### GET `/questions/:id`
- Purpose: Get one question with answers (admin only).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`, `403`, `404`
- Example response (`200`):
```json
{
  "id": 55,
  "text": "Pregunta",
  "answers": [{ "id": 1, "text": "A", "is_correct": false }]
}
```

### POST `/questions`
- Purpose: Create question with optional nested answers (admin only).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `201`, `401`, `403`, `422`, `400`
- Example response (`201`):
```json
{ "id": 56, "text": "Nueva pregunta" }
```

### PUT/PATCH `/questions/:id`
- Purpose: Update question (admin only).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `200`, `401`, `403`, `404`, `422`
- Example response (`200`):
```json
{ "id": 56, "text": "Pregunta actualizada" }
```

### DELETE `/questions/:id`
- Purpose: Delete question (admin only).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `204`, `401`, `403`, `404`
- Example response (`204`): no body.

## Exams

### GET `/exams`
- Purpose: List exams with exam questions. A player sees only `active` exams; an admin sees all.
- Required headers: `Authorization: Bearer <JWT>`
- Query params: `category_id` (optional). Pagination is opt-in: with `?page` (and optional `?per_page`, default 20) the response is the paginated object below; without `page` it is a plain array (backward compatible for the frontend).
- Status codes: `200`, `401`
- Example response (`200`, no `page`) — plain array:
```json
[
  {
    "id": 2,
    "name": "Simulacro ENARM",
    "active": true,
    "passing_score": 70,
    "time_limit": 60,
    "exam_questions": [{ "id": 11, "question_id": 55, "position": 1 }]
  }
]
```
- Example response (`200`, with `?page=1`):
```json
{
  "current_page": 1,
  "per_page": 20,
  "total_entries": 2,
  "exams": [ { "id": 2, "name": "Simulacro ENARM", "active": true, "passing_score": 70, "time_limit": 60 } ]
}
```

### GET `/exams/:id`
- Purpose: Get one exam (admin only).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`, `403`, `404`
- Example response (`200`):
```json
{
  "id": 2,
  "name": "Simulacro ENARM",
  "exam_questions": [{ "id": 11, "question_id": 55, "position": 1 }]
}
```

### POST `/exams`
- Purpose: Create exam (admin only).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Body: `name`, `description`, `category_id`, `active` (bool), `passing_score` (int), `time_limit` (int, minutes), `exam_questions_attributes`
- Status codes: `201`, `401`, `403`, `422`, `400`
- Example response (`201`):
```json
{ "id": 3, "name": "Examen nuevo", "category_id": 1, "active": true, "passing_score": 70, "time_limit": 60 }
```

### PUT/PATCH `/exams/:id`
- Purpose: Update exam (admin only).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Body: same fields as POST.
- Status codes: `200`, `401`, `403`, `404`, `422`
- Example response (`200`):
```json
{ "id": 3, "name": "Examen actualizado", "active": false, "passing_score": 80, "time_limit": 45 }
```

### DELETE `/exams/:id`
- Purpose: Delete exam (admin only).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `204`, `401`, `403`, `404`
- Example response (`204`): no body.

## Practice Answers

### POST `/user_answers` (alias: `/player_answers`)
- Purpose: Submit one or more practice answers and get feedback.
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `201`, `401`, `422`, `400`
- Example response (`201`):
```json
{
  "message": "Respuestas guardadas correctamente!",
  "results": [
    {
      "question_id": 55,
      "answer_id": 1,
      "is_correct": false,
      "explanation": "Explicación de la opción elegida",
      "correct_answer": {
        "id": 2,
        "text": "Opción correcta",
        "explanation": "Explicación correcta"
      }
    }
  ],
  "unlocked_achievements": [{ "id": 3, "name": "Racha de 10" }]
}
```

### GET `/user_answers` (alias: `/player_answers`)
- Purpose: Get answer history of authenticated user.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
[
  { "id": 1, "question_id": 55, "answer_id": 1, "is_correct": false }
]
```

## User Exams

### GET `/user_exams`
- Purpose: List exam attempts of authenticated user.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
[
  { "id": 7, "exam_id": 2, "status": "completed", "score": 68.5 }
]
```

### GET `/user_exams/:id`
- Purpose: Get one exam attempt with exam content + submitted answers.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`, `404`
- Example response (`200`):
```json
{
  "id": 7,
  "status": "in_progress",
  "exam": {
    "id": 2,
    "exam_questions": [
      {
        "id": 11,
        "question": {
          "id": 55,
          "text": "Pregunta",
          "answers": [{ "id": 1, "text": "A", "is_correct": false }]
        }
      }
    ]
  },
  "user_exam_answers": []
}
```

### POST `/user_exams`
- Purpose: Start a new exam attempt.
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Body: `exam_id`
- Status codes: `201`, `401`, `404`, `422`
- Example response (`201`):
```json
{
  "id": 8,
  "exam_id": 2,
  "status": "in_progress",
  "started_at": "2026-02-28T16:00:00Z"
}
```

### PUT/PATCH `/user_exams/:id`
- Purpose: Submit answers and complete exam attempt.
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `200`, `401`, `404`, `422`, `500`
- Example response (`200`):
```json
{
  "user_exam": { "id": 8, "status": "completed", "score": 72.0 },
  "score": 72.0,
  "unlocked_achievements": [{ "id": 5, "name": "Primer examen" }]
}
```

## Achievements

### GET `/achievements`
- Purpose: List achievement catalog.
- Required headers: none
- Status codes: `200`
- Example response (`200`):
```json
[
  { "id": 1, "name": "Primer paso", "description": "Responder 1 pregunta", "points": 10 }
]
```

### POST `/achievements`
- Purpose: Create achievement (admin only).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `201`, `401`, `403`, `422`, `400`
- Example response (`201`):
```json
{ "id": 12, "name": "Racha 50", "description": "50 correctas", "points": 100 }
```

### PUT/PATCH `/achievements/:id`
- Purpose: Update achievement (admin only).
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `200`, `401`, `403`, `404`, `422`
- Example response (`200`):
```json
{ "id": 12, "name": "Racha 50", "description": "50 correctas seguidas", "points": 120 }
```

### DELETE `/achievements/:id`
- Purpose: Delete achievement (admin only).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `204`, `401`, `403`, `404`
- Example response (`204`): no body.

### GET `/users/:user_id/achievements`
- Purpose: List achievements unlocked by a user.
- Required headers: none
- Status codes: `200`, `404`
- Example response (`200`):
```json
[
  {
    "id": 1,
    "name": "Primer paso",
    "description": "Responder 1 pregunta",
    "points": 10,
    "achieved_at": "2026-02-10T10:00:00Z",
    "progress": 100
  }
]
```

## Flashcards

### GET `/flashcards`
- Purpose: List flashcards (optional `category_id` filter).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
[
  { "id": 1, "question": "¿Qué es choque séptico?", "category_id": 2 }
]
```

### GET `/flashcards/:id`
- Purpose: Get one flashcard by ID.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`, `404`
- Example response (`200`):
```json
{
  "id": 1,
  "question": "¿Qué es choque séptico?",
  "answer": "Disfunción orgánica por respuesta desregulada a infección",
  "category_id": 2
}
```

### GET `/flashcards/due`
- Purpose: List due flashcards for spaced repetition.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
[
  {
    "id": 14,
    "flashcard_id": 1,
    "next_review_at": "2026-02-28T18:00:00Z",
    "flashcard": { "id": 1, "question": "¿Qué es choque séptico?" }
  }
]
```

### POST `/flashcards/:id/review`
- Purpose: Submit review quality score for a flashcard.
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Body: `quality` (0-5)
- Status codes: `200`, `401`, `404`, `422`
- Example response (`200`):
```json
{
  "id": 14,
  "flashcard_id": 1,
  "interval": 3,
  "ease_factor": 2.5,
  "next_review_at": "2026-03-03T18:00:00Z"
}
```

## Specialists

### GET `/specialists`
- Purpose: List verified specialists.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
[
  {
    "id": 3,
    "name": "Dra. Rivera",
    "specialist_profile": { "specialty": "Ginecología", "is_verified": true }
  }
]
```

### GET `/specialists/:id`
- Purpose: Get specialist profile.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`, `404`
- Example response (`200`):
```json
{
  "id": 3,
  "name": "Dra. Rivera",
  "specialist_profile": { "specialty": "Ginecología", "is_verified": true }
}
```

## Messages

### GET `/messages`
- Purpose: List users with conversations with current user.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
[
  { "id": 4, "name": "Dr. López", "email": "drlopez@example.com" }
]
```

### GET `/messages/:id`
- Purpose: Get conversation with user `:id` and mark received messages as read.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
[
  { "id": 11, "sender_id": 2, "receiver_id": 4, "content": "Hola", "read_at": "2026-02-28T16:05:00Z" }
]
```

### POST `/messages`
- Purpose: Send message to another user.
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `201`, `401`, `422`, `400`
- Example response (`201`):
```json
{
  "id": 20,
  "sender_id": 2,
  "receiver_id": 4,
  "content": "Gracias por la asesoría"
}
```

## AI Endpoints (Admin)

### POST `/v2/ai/generate-flashcards`
- Purpose: Generate flashcards with AI.
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Body: `topic` (required), `count` (1-20, default 5), `difficulty` (default "intermedio"), `save` (boolean, default `true`)
- Access: any authenticated user (not admin-only).
- Behavior:
  - `save=true` (default): saves each flashcard with `status: "waiting_approval"`, links it to the
    current user, and returns the saved flashcards. The client must **not** save them again
    via `POST /v2/flashcards` (that would duplicate them).
  - `save=false`: returns the suggestions without persisting them, for clients that let the
    user edit before saving (e.g. the flashcard creator form).
- Status codes: `200`, `400`, `401`, `422`, `503`
- `503`: the AI service is not configured yet (`GOOGLE_API_KEY` missing). Response:
  `{ "error": "La generacion con IA todavia no esta disponible", "available": false }`
- Example response (`200`):
```json
[
  {
    "id": 42,
    "front": "¿Cuál es el mecanismo de la resistencia a la insulina?",
    "back": "Defecto de la señal de insulina en Muscle, hígado y tejido adiposo.",
    "status": "waiting_approval",
    "category_id": null,
    "user_id": 7
  }
]
```

## Password Reset

### POST `/users/password/forgot`
- Purpose: Request a password reset email.
- Required headers: `Content-Type: application/json`
- Body: `email`
- Status codes: `200`
- Notes: always returns `200` with the same message, whether or not the email is
  registered, so it does not leak which emails exist. The token is valid for 30
  minutes and can only be used once. Requires SMTP to be configured
  (`SMTP_ADDRESS`, `SMTP_USERNAME`, `SMTP_PASSWORD`); if the delivery fails it is
  logged, not raised.
- Example response (`200`):
```json
{
  "message": "Si el correo está registrado, recibirás las instrucciones para restablecer tu contraseña."
}
```

### POST `/users/password/reset`
- Purpose: Set a new password using a reset token.
- Required headers: `Content-Type: application/json`
- Body: `token`, `password`, `password_confirmation`
- Status codes: `200`, `400` (invalid/expired/used token), `422` (password invalid)
- Example response (`200`):
```json
{
  "message": "Tu contraseña fue actualizada. Ya puedes iniciar sesión."
}
```

### GET `/users/password/reset/validate`
- Purpose: Check whether a reset token is still valid.
- Required headers: none
- Query params: `token`
- Status codes: `200`
- Example response (`200`):
```json
{ "valid": true }
```

### GET `/reset-password`
- Purpose: Redirect from the emailed link to the web app.
- Query params: `token`
- Status codes: `302` (redirect to `{APP_URL}/reset-password?token=...`)

### GET `/v2/payments/plans`
- Purpose: List the available plans with real prices (no Stripe call).
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
{
  "plans": [
    {
      "id": "premium_monthly",
      "name": "ENARM Premium Mensual",
      "amount_cents": 9900,
      "currency": "mxn",
      "interval": "month",
      "tax_included": false
    }
  ]
}
```
- Notes: `id` is the `planId` accepted by `create-checkout-session`. Prices come from
  `StripeService::PLANS`. There is no tax rule in the project, so `tax_included` is
  `false` and `amount_cents` is what Stripe charges. Works even if Stripe is not configured.

### POST `/v2/payments/create-checkout-session`
- Purpose: Create a Stripe Checkout session for a subscription.
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Body: `planId` (required, e.g. `premium_monthly`), `successUrl`, `cancelUrl` (optional).
- Notes: the price is defined server-side (`StripeService::PLANS`) and charged in MXN.
  The client never sends an amount.
- Status codes: `200`, `400` (unknown plan), `401`, `502` (Stripe error), `503` (not configured)
- `503`: Stripe is not configured yet. Response: `{ "error": "Los pagos todavía no están disponibles", "available": false }`
- Example response (`200`):
```json
{
  "url": "https://checkout.stripe.com/c/pay/cs_test_xxx",
  "session_id": "cs_test_xxx"
}
```

### POST `/v2/payments/webhook`
- Purpose: Receive Stripe subscription events (signature verified).
- Required headers: `Stripe-Signature`
- Status codes: `200`, `400`, `502`
- Example response (`200`):
```json
{ "received": true }
```

### POST `/ai/generate_question`
- Purpose: Generate a medical question from prompt.
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `200`, `401`, `403`
- Example response (`200`):
```json
{
  "question": "Paciente con dolor torácico...",
  "answers": [{ "text": "A", "is_correct": true }]
}
```

### POST `/ai/generate_clinical_case`
- Purpose: Generate clinical case from prompt.
- Required headers: `Authorization: Bearer <JWT>`, `Content-Type: application/json`
- Status codes: `200`, `401`, `403`
- Example response (`200`):
```json
{
  "clinical_case": {
    "name": "Caso generado",
    "questions": [{ "text": "Pregunta 1" }]
  }
}
```

### POST `/ai/bulk_create_exam`
- Purpose: Parse PDF and create exam + questions + clinical cases.
- Required headers: `Authorization: Bearer <JWT>`
- Content type: `multipart/form-data`
- Required form fields: `file`, `category_id`
- Status codes: `201`, `400`, `401`, `403`, `422`
- Example response (`201`):
```json
{
  "id": 9,
  "name": "Examen desde PDF",
  "exam_questions": [
    {
      "id": 90,
      "question": {
        "id": 500,
        "text": "Pregunta importada",
        "answers": [{ "id": 1001, "text": "A", "is_correct": false }]
      }
    }
  ]
}
```

## Leaderboard and Health

### GET `/leaderboard`
- Purpose: Top 10 users by achievement points.
- Required headers: `Authorization: Bearer <JWT>`
- Status codes: `200`, `401`
- Example response (`200`):
```json
[
  { "username": "ana", "total_points": 420 }
]
```

### GET `/up`
- Purpose: Health check endpoint.
- Required headers: none
- Status codes: `200`
- Example response (`200`):
```json
{ "status": "ok" }
```

## Error Format (Common)

- Unauthorized:
```json
{ "error": "No autorizado" }
```
- Forbidden:
```json
{ "error": "Acceso restringido a administradores" }
```
- Validation:
```json
{ "errors": ["Campo X no puede estar en blanco"] }
```

---

## API de Achievements (crear, editar, eliminar)

Los logros se pueden **listar** sin autenticación. **Crear, actualizar y eliminar** requieren usuario **admin** (token JWT de un usuario con `role: admin`).

### Endpoints

| Método | Ruta | Auth | Descripción |
|--------|------|------|-------------|
| GET | `/achievements` | No | Lista todos los logros |
| POST | `/achievements` | Admin | Crea un logro |
| PATCH/PUT | `/achievements/:id` | Admin | Actualiza un logro |
| DELETE | `/achievements/:id` | Admin | Elimina un logro |

### Crear un logro (POST /achievements)

Cuerpo JSON (todos los campos del `achievement` son obligatorios salvo `icon_url`):

- **name** (string): nombre único del logro.
- **description** (string): descripción.
- **icon_url** (string, opcional): URL de una imagen para el logro (cualquier URL de imagen válida; por ahora da igual si en la UI se sube archivo o se pega URL, el backend solo guarda la URL final).
- **points** (integer): puntos que otorga.
- **criteria** (objeto): criterio para desbloquear. Ejemplos:
  - Por exámenes completados: `{ "type": "exams_completed", "count": 5 }`
  - Por precisión en categoría: `{ "type": "category_accuracy", "category_id": 1, "accuracy_threshold": 80, "min_exams_in_category": 2 }`

**Ejemplo con curl:**

```bash
# 1. Login como admin y guardar el token
TOKEN=$(curl -s -X POST http://localhost:3000/users/login \
  -H "Content-Type: application/json" \
  -d '{"email":"admin@example.com","password":"password"}' | jq -r '.token')

# 2. Crear logro
curl -X POST http://localhost:3000/achievements \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $TOKEN" \
  -d '{
    "achievement": {
      "name": "Estudiante Constante",
      "description": "Completa 3 exámenes en total.",
      "icon_url": "constant.png",
      "points": 30,
      "criteria": { "type": "exams_completed", "count": 3 }
    }
  }'
```

**Respuesta 201:** JSON del logro creado (sin `created_at`/`updated_at`).  
**401:** No autorizado (falta token).  
**403:** No admin.  
**422:** Errores de validación (ej. `name` repetido, campos obligatorios faltantes).

### Actualizar un logro (PATCH /achievements/:id)

Solo se envían los atributos a cambiar.

```bash
curl -X PATCH http://localhost:3000/achievements/1 \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $TOKEN" \
  -d '{"achievement": {"name": "Nuevo nombre", "points": 20}}'
```

### Eliminar un logro (DELETE /achievements/:id)

```bash
curl -X DELETE http://localhost:3000/achievements/1 \
  -H "Authorization: Bearer $TOKEN"
```

Respuesta: **204 No Content** si se eliminó correctamente.

### Tests

Los endpoints de create/update/destroy están cubiertos en:

- `test/controllers/achievements_controller_test.rb`: creación con admin, rechazo sin auth, actualización y borrado como admin.

Para ejecutar solo esos tests:

```bash
bundle exec rails test test/controllers/achievements_controller_test.rb
```

### Prompt para Lovable: formulario de logros con criteria

Copia y pega este bloque en Lovable para que el formulario "Nuevo logro" / "Editar logro" envíe el payload que espera la API (objeto `criteria` según el tipo de criterio).

---

**Prompt para Lovable:**

Modifica el formulario de crear/editar logro para que envíe exactamente este payload a la API:

- **URL:** `POST /achievements` (crear) y `PATCH /achievements/:id` (editar).
- **Headers:** `Content-Type: application/json` y `Authorization: Bearer <token>` (token del usuario admin).
- **Body (crear):** un objeto con clave `achievement` que tenga:
  - `name` (string, obligatorio)
  - `description` (string, obligatorio)
  - `icon_url` (string, opcional): URL de la imagen del logro (si el usuario sube imagen, primero subirla a tu storage y usar la URL resultante aquí)
  - `points` (number, obligatorio)
  - `criteria` (objeto, obligatorio): depende del "Tipo de criterio" seleccionado:

  1. **Exámenes completados** (tipo `exams_completed`):  
     `criteria = { type: "exams_completed", count: <número del campo "Cantidad requerida"> }`

  2. **Precisión en categoría** (tipo `category_accuracy`):  
     `criteria = { type: "category_accuracy", category_id: <id de la categoría elegida>, accuracy_threshold: <porcentaje>, min_exams_in_category: <mínimo de exámenes en esa categoría> }`  
     (Necesitas un selector de categoría que devuelva el `id` de la categoría; el backend tiene `GET /categories` para listarlas.)

- El backend hoy solo evalúa estos dos tipos (`exams_completed` y `category_accuracy`). En el dropdown "Tipo de criterio" puedes mostrar solo esos dos, o más opciones y mapear las no implementadas a uno de estos por ahora.
- El campo "Categoría" de la UI (Progreso, exploración, etc.) puede quedarse solo para filtro/etiqueta; por ahora no lo envíes en el body (el API no lo tiene).
- El toggle "Logro activo" puedes dejarlo en la UI pero no lo envíes al API por ahora (o siempre envía `active: true` si más adelante el backend lo soporta).

Al editar, envía en el body solo los campos que cambien, dentro de `achievement` (por ejemplo `{ achievement: { name: "...", criteria: { ... } } }`).
