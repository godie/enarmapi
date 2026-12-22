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

  # GET /v2/admin/flashcards/pending — flashcards generadas por IA en espera
  def pending_flashcards
    cards = Flashcard.where(status: "waiting_approval").order(:created_at, :id)
    render json: cards.map { |c| { id: c.id, front: c.front, back: c.back, status: c.status } }
  end

  # POST /v2/admin/flashcards/:id/approve|reject
  def approve_flashcard
    moderate_flashcard("published")
  end

  def reject_flashcard
    moderate_flashcard("not_approved")
  end

  # POST /v2/admin/contributions/:id/approve|reject
  # Solo casos pendientes: las contribuciones ya moderadas responden 404 con
  # mensaje generico. Ver enarmapi#145.
  def approve_contribution
    moderate_contribution("published")
  end

  def reject_contribution
    moderate_contribution("rejected")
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

  def approve_question_contribution
    moderate_question_contribution("published")
  end

  def reject_question_contribution
    moderate_question_contribution("rejected")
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

  def moderate_question_contribution(status)
    result = nil
    chosen_id = params[:correct_answer_id].to_s

    Question.transaction do
      question = Question.lock.find_by(id: params[:id], status: :pending)
      if question.nil?
        result = :not_found
        next
      end

      if status == "published"
        unless chosen_id.match?(/\A[1-9]\d*\z/) && question.answers.exists?(id: chosen_id.to_i)
          result = :invalid_key
          raise ActiveRecord::Rollback
        end
      end

      attrs = { status: status }
      attrs[:rejection_reason] = params[:rejection_reason].to_s.strip if status == "rejected"
      if status == "published"
        question.confirming_key = true
        question.answers.where.not(id: chosen_id.to_i).update_all(is_correct: false)
        question.answers.find(chosen_id.to_i).update!(is_correct: true)
        attrs[:needs_review] = false
      end

      if question.update(attrs)
        result = { id: question.id, status: question.status }
      else
        result = :invalid
      end
    end

    case result
    when :not_found
      render json: { error: "Contribución no encontrada" }, status: :not_found
    when :invalid_key
      render json: { error: "La contribución no tiene una clave de respuesta válida" },
             status: :unprocessable_entity
    when :invalid
      render json: { errors: [ "No se pudo completar la moderación" ] }, status: :unprocessable_entity
    else
      render json: result
    end
  end

  def moderate_contribution(status)
    result = nil
    ClinicalCase.transaction do
      # Bloqueo de fila: una segunda moderacion concurrente ya no ve pending.
      clinical_case = ClinicalCase.lock.find_by(id: params[:id], status: :pending)
      if clinical_case.nil?
        result = :not_found
        next
      end

      if status == "published" && !publishable_contribution?(clinical_case)
        result = :invalid_key
        raise ActiveRecord::Rollback
      end

      attrs = { status: status }
      attrs[:rejection_reason] = params[:rejection_reason].to_s.strip if status == "rejected"
      if clinical_case.update(attrs)
        result = { id: clinical_case.id, status: clinical_case.status }
      else
        result = :invalid
      end
    end

    case result
    when :not_found
      render json: { error: "Contribución no encontrada" }, status: :not_found
    when :invalid_key
      render json: { error: "La contribución no tiene una clave de respuesta válida" },
             status: :unprocessable_entity
    when :invalid
      render json: { errors: [ "No se pudo completar la moderación" ] }, status: :unprocessable_entity
    else
      render json: result
    end
  end

  # No se publica nada sin claves confirmadas. Una sola query agrupada.
  # Nunca fija is_correct: solo valida. Ver enarmapi#145.
  def publishable_contribution?(clinical_case)
    question_ids = clinical_case.questions.pluck(:id)
    return false if question_ids.empty?
    return false if Question.where(id: question_ids, needs_review: true).exists?

    counts = Answer.where(question_id: question_ids, is_correct: true).group(:question_id).count
    question_ids.all? { |id| counts[id] == 1 }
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
