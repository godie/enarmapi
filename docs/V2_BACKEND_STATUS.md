# ENARM V2 — Estado del Backend

Verificación del contrato V2 frente a lo que consume el frontend (`enarmweb`).
Última actualización: 11 dic 2026, sobre `main` @ `1542175`.

## Implementado

| Endpoint | Controlador | Estado |
|----------|-------------|--------|
| `GET /v2/leaderboard/national` | `V2LeaderboardController#national` | ✅ |
| `GET /v2/images/bank` | `V2ImagesController#bank` | ✅ |
| `GET /v2/flashcards/review` | `V2FlashcardsController#review` | ✅ |
| `POST /v2/flashcards/review/:id/answer` | `V2FlashcardsController#answer` | ✅ |
| `POST /v2/flashcards` | `V2FlashcardsController#create` | ✅ |
| `GET /v2/knowledge-base` | `V2KnowledgeBaseController#index` | ✅ |
| `GET /v2/errors/summary` | `V2ErrorsController#summary` | ✅ |
| `GET /v2/coupons/me` | `V2CouponsController#me` | ✅ |
| `POST /v2/ai/generate-flashcards` | `V2AiController#generate_flashcards` | ✅ contrato acordado (b) |

## Unificación del prefijo `/v2/` (issue #129)

Todo endpoint V2 nuevo vive bajo `/v2/`. Rutas implementadas:

| Endpoint | Controlador | Estado |
|----------|-------------|--------|
| `GET /v2/users/:id/public-profile` | `V2UsersController#public_profile` | ✅ stats + logros del usuario |
| `GET /v2/admin/stats` | `V2AdminController#stats` | ✅ contadores globales (admin); `newSubscriptions` cuenta suscripciones, `revenueToday` suma el precio del plan, `services` reporta si IA/Stripe están configurados |
| `POST /v2/payments/create-checkout-session` | `V2PaymentsController#create_checkout_session` | ✅ Stripe (MXN) |
| `POST /v2/payments/webhook` | `V2PaymentsController#webhook` | ✅ eventos de Stripe |

El frontend (`enarmweb`) tiene sus servicios alineados a estas mismas rutas.

## AI Flashcard Generator — contrato acordado (issue #128, opción b)

`POST /v2/ai/generate-flashcards` acepta `{ topic, count, difficulty, save }`.

- **Rol**: cualquier usuario autenticado (ya no exige admin).
- **`save=true`** (default): el backend guarda las flashcards con `status: "waiting_approval"`,
  las asocia al usuario y devuelve las flashcards ya guardadas. El frontend **no** debe
  volver a guardarlas con `POST /v2/flashcards` (eso duplicaba las tarjetas).
- **`save=false`**: devuelve sugerencias sin persistir, para que el usuario las edite
  antes de guardarlas desde el formulario (`V2FlashcardCreator` usa este modo).

## Pagos con Stripe (issue #126)

`POST /v2/payments/create-checkout-session` crea la sesión de checkout real.

- **Proveedor**: Stripe. La cuenta es de México: cobra tarjetas mexicanas
  (Visa/Mastercard/Amex) en MXN. Ver <https://stripe.com/mx/pricing>.
- El monto lo define el servidor (`StripeService::PLANS`); el cliente solo manda el `planId`.
- Devuelve `{ url, session_id }`; el frontend redirige con `window.location.href = url`.
- `POST /v2/payments/webhook` recibe los eventos de Stripe (firma verificada) y
  actualiza el estado de la suscripción.
- ENV requeridas: `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, `APP_URL`
  (opcional: `STRIPE_PRICE_PREMIUM_MONTHLY` para reutilizar un Price de Stripe).

---

## Moderación de contribuciones (issue #145)

El listado de contribuciones pendientes usa `GET /clinical_cases?status=pending`
(solo admin; el jugador ve únicamente `published`).

- `POST /v2/admin/contributions/:id/approve` — publica un caso `pending`.
- `POST /v2/admin/contributions/:id/reject` — rechaza con `rejection_reason`
  obligatoria; sin ella responde 422.

Ambos exigen admin (401 sin auth, 403 para jugadores). Un caso ya moderado
responde 404 con mensaje genérico. Los errores no incluyen contenido del caso.

---

Pendientes de backend, con su issue de seguimiento en GitHub:
1. Configurar `STRIPE_SECRET_KEY` / `STRIPE_WEBHOOK_SECRET` / `APP_URL` en el entorno y
   apuntar el webhook de Stripe a `POST /v2/payments/webhook`.
2. Aprobar flashcards con `status: "waiting_approval"` (no hay endpoint de aprobación todavía).
