class V2AdminController < ApplicationController
  before_action :authenticate_admin!

  # GET /v2/admin/stats
  def stats
    start_of_day = Date.today.beginning_of_day

    render json: {
      totalUsers: User.count,
      activeUsersToday: active_users_today(start_of_day),
      newSubscriptions: User.where("created_at >= ?", start_of_day).count,
      revenueToday: 0.0
    }
  end

  # GET /v2/admin/flashcards/pending — flashcards generadas por IA en espera
  def pending_flashcards
    cards = Flashcard.where(status: "waiting_approval").order(:created_at)
    render json: cards.map { |c| { id: c.id, front: c.front, back: c.back, status: c.status } }
  end

  # POST /v2/admin/flashcards/:id/approve|reject
  def approve_flashcard
    moderate_flashcard("published")
  end

  def reject_flashcard
    moderate_flashcard("not_approved")
  end

  private

  def moderate_flashcard(status)
    card = Flashcard.find_by(id: params[:id], status: "waiting_approval")
    return render(json: { error: "Flashcard no encontrada o ya moderada" }, status: :not_found) unless card

    card.update!(status: status)
    render json: { id: card.id, status: card.status }
  end

  # No hay columna de ultimo login; "activo hoy" = respondio algo hoy.
  def active_users_today(start_of_day)
    User.joins(:user_answers)
        .where("user_answers.created_at >= ?", start_of_day)
        .distinct
        .count
  end
end
