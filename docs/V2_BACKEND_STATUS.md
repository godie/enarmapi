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

## Faltantes (el frontend ya los consume)

### `GET /users/:id/public-profile`
El frontend lo llama desde `UserService.getPublicProfile` (pantalla `V2PublicProfile`).
No existe la ruta ni la acción. El ítem del lado de `enarmweb` dice `/v2/users/:id/public-profile`,
pero el servicio del frontend usa `users/:id/public-profile` (sin prefijo `v2/`). Definir la ruta final.

### `POST /payments/create-checkout-session`
El frontend lo llama desde `PaymentService.createCheckoutSession` (pantalla `V2Checkout`).
No existe ruta, controlador ni gem `stripe`. Implementación desde cero.

### `GET /v2/admin/stats`
El frontend lo llama desde `UserService.getAdminStats` (pantalla `V2AdminDashboard`).
No existe. El listado de usuarios (`GET /users`, admin) sí existe.

## Por aclarar: AI Flashcard Generator

`POST /v2/ai/generate-flashcards` acepta `{ topic, count, difficulty }`, pero:
- requiere rol **admin** (`before_action :authenticate_admin!`), y
- **guarda** las flashcards con `status: "waiting_approval"` en vez de devolver sugerencias.

El frontend espera un array de sugerencias y guarda cada una con `POST /v2/flashcards`.
Decidir el contrato: el backend devuelve sugerencias sin persistir, o el frontend asume el guardado.

---

Pendientes de backend, con su issue de seguimiento en GitHub:
1. `GET /users/:id/public-profile`
2. `POST /payments/create-checkout-session`
3. `GET /v2/admin/stats`
4. Contrato de `POST /v2/ai/generate-flashcards`
