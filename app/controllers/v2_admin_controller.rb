class V2AdminController < ApplicationController
  before_action :authenticate_admin!

  # GET /v2/admin/stats
  def stats
    start_of_day = Date.today.beginning_of_day
    subscriptions_today = Subscription.where("subscriptions.created_at >= ?", start_of_day)

    render json: {
      totalUsers: User.count,
      activeUsersToday: active_users_today(start_of_day),
      newSubscriptions: subscriptions_today.count,
      revenueToday: revenue_today(subscriptions_today),
      # Estado real de los servicios (no lo que muestre el front a mano).
      services: {
        ai: GenerativeAiService.configured?,
        stripe: StripeService.configured?
      }
    }
  end

  DEFAULT_PENDING_PER_PAGE = 50

  # GET /v2/admin/flashcards/pending — flashcards generadas por IA en espera
  def pending_flashcards
    cards = Flashcard.where(status: "waiting_approval")
      .order(:created_at, :id)
      .paginate(pagination_params(default_per_page: DEFAULT_PENDING_PER_PAGE))
    render json: cards.map { |c| { id: c.id, front: c.front, back: c.back, status: c.status } }
  end

  # POST /v2/admin/flashcards/:id/approve|reject
  def approve_flashcard
    moderate_flashcard("published")
  end

  def reject_flashcard
    moderate_flashcard("not_approved")
  end

  # PUT/PATCH /v2/admin/flashcards/:id
  def update_flashcard
    card = Flashcard.find_by(id: params[:id])
    return render json: { error: "Flashcard no encontrada" }, status: :not_found unless card

    if card.update(flashcard_params)
      render json: flashcard_json(card)
    else
      render json: { errors: card.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # DELETE /v2/admin/flashcards/:id
  # ?soft=true marca status "deleted" en vez de borrar la fila.
  def destroy_flashcard
    card = Flashcard.find_by(id: params[:id])
    return render json: { error: "Flashcard no encontrada" }, status: :not_found unless card

    if ActiveModel::Type::Boolean.new.cast(params[:soft])
      card.update!(status: "deleted")
      render json: flashcard_json(card)
    else
      card.destroy
      head :no_content
    end
  end

  private

  def flashcard_params
    params.require(:flashcard).permit(:front, :back, :category_id, :status, :tags)
  end

  def flashcard_json(card)
    { id: card.id, front: card.front, back: card.back, category_id: card.category_id, status: card.status, tags: card.tags }
  end

  def moderate_flashcard(status)
    card = Flashcard.find_by(id: params[:id], status: "waiting_approval")
    return render(json: { error: "Flashcard no encontrada o ya moderada" }, status: :not_found) unless card

    card.update!(status: status)
    render json: { id: card.id, status: card.status }
  end

  # La tabla subscriptions no guarda importe; se toma del plan en StripeService.
  # Es una estimacion: lo suscrito hoy, no un cobro conciliado de Stripe.
  def revenue_today(subscriptions_today)
    subscriptions_today.sum { |s| StripeService.plan_amount(s.plan) }.round(2)
  end

  # No hay columna de ultimo login; "activo hoy" = respondio algo hoy.
  def active_users_today(start_of_day)
    User.joins(:user_answers)
        .where("user_answers.created_at >= ?", start_of_day)
        .distinct
        .count
  end
end
