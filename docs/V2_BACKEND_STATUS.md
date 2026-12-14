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
| `POST /v2/ai/generate-flashcards` | `V2AiController#generate_flashcards` | ⚠️ ver abajo |

## Unificación del prefijo `/v2/` (issue #129)

Todo endpoint V2 nuevo vive bajo `/v2/`. Rutas implementadas:

| Endpoint | Controlador | Estado |
|----------|-------------|--------|
| `GET /v2/users/:id/public-profile` | `V2UsersController#public_profile` | ✅ stats + logros del usuario |
| `GET /v2/admin/stats` | `V2AdminController#stats` | ✅ contadores globales (admin) |
| `POST /v2/payments/create-checkout-session` | `V2PaymentsController#create_checkout_session` | ⚠️ ruta lista, responde `501`; falta proveedor (#126) |

El frontend (`enarmweb`) tiene sus servicios alineados a estas mismas rutas.

## Por aclarar: AI Flashcard Generator

`POST /v2/ai/generate-flashcards` acepta `{ topic, count, difficulty }`, pero:
- requiere rol **admin** (`before_action :authenticate_admin!`), y
- **guarda** las flashcards con `status: "waiting_approval"` en vez de devolver sugerencias.

El frontend espera un array de sugerencias y guarda cada una con `POST /v2/flashcards`.
Decidir el contrato: el backend devuelve sugerencias sin persistir, o el frontend asume el guardado.

---

Pendientes de backend, con su issue de seguimiento en GitHub:
1. Integrar el proveedor de pagos en `POST /v2/payments/create-checkout-session` (#126).
2. Contrato de `POST /v2/ai/generate-flashcards` (#128).
