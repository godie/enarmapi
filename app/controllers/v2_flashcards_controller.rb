class V2FlashcardsController < ApplicationController
  MAX_BATCH_SIZE = V2AiController::MAX_FLASHCARDS

  before_action :authenticate_user!

  def create
    status = Current.user.admin? ? "published" : "waiting_approval"
    attrs = flashcard_params.merge(status: status)

    flashcard = Flashcard.new(attrs.merge(user: Current.user))
    unless flashcard.valid?
      return render json: { errors: flashcard.errors.full_messages }, status: :unprocessable_content
    end

    created = Flashcard.create_for_user!(
      user: Current.user,
      attributes_list: [ attrs ],
      enforce_pending_cap: !Current.user.admin?
    ).first

    render json: created, status: :created
  rescue Flashcard::PendingCapExceeded => e
    render json: { error: e.message }, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid => e
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
  end

  def batch
    raw_flashcards = params[:flashcards]
    unless raw_flashcards.is_a?(Array) && raw_flashcards.any?
      return render json: { error: "Debes enviar al menos una flashcard" }, status: :unprocessable_content
    end

    if raw_flashcards.size > MAX_BATCH_SIZE
      return render json: { error: "No puedes guardar más de #{MAX_BATCH_SIZE} flashcards a la vez" }, status: :unprocessable_content
    end

    unless raw_flashcards.all? { |item| item.is_a?(ActionController::Parameters) || item.is_a?(Hash) }
      return render json: { error: "Formato de flashcards inválido" }, status: :unprocessable_content
    end

    status = Current.user.admin? ? "published" : "waiting_approval"
    default_category_id = params[:specialtyId].presence || params[:specialty_id].presence

    attributes_list = raw_flashcards.map do |item|
      batch_flashcard_params(item, default_category_id: default_category_id).merge(status: status)
    end

    invalid_record = attributes_list.map { |attrs| Flashcard.new(attrs.merge(user: Current.user)) }.find { |card| !card.valid? }
    if invalid_record
      return render json: { errors: invalid_record.errors.full_messages }, status: :unprocessable_content
    end

    created = Flashcard.create_for_user!(
      user: Current.user,
      attributes_list: attributes_list,
      enforce_pending_cap: !Current.user.admin?
    )

    render json: created, status: :created
  rescue Flashcard::PendingCapExceeded => e
    render json: { error: e.message, error_code: "pending_flashcard_cap_exceeded" }, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid => e
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
  end

  def review
    # Obtener flashcards pendientes de repaso para el usuario actual
    user_flashcards = Current.user.user_flashcards
                             .due
                             .joins(:flashcard)
                             .merge(Flashcard.visible_to(Current.user))
                             .includes(flashcard: :category)
                             .limit(20)

    render json: {
      flashcards: user_flashcards.map { |uf|
        {
          id: uf.flashcard.id,
          front: uf.flashcard.front,
          back: uf.flashcard.back,
          category: uf.flashcard.category&.name || "General"
        }
      }
    }
  end

  def answer
    user_flashcard = Current.user.user_flashcards
                            .joins(:flashcard)
                            .merge(Flashcard.visible_to(Current.user))
                            .find_by(flashcard_id: params[:id])

    if user_flashcard
      user_flashcard.review(params[:quality].to_i)
      render json: { message: "Respuesta registrada", next_review: user_flashcard.next_review }
    else
      render json: { error: "Flashcard no encontrada para este usuario" }, status: :not_found
    end
  end

  private

  def flashcard_params
    # Mapear specialtyId/specialty_id a category_id. El frontend manda
    # specialty_id (V2FlashcardCreator) y specialtyId (otros consumidores).
    p = params.permit(:front, :back, :specialtyId, :specialty_id, :tags)
    {
      front: p[:front],
      back: p[:back],
      category_id: p[:specialtyId].presence || p[:specialty_id],
      tags: p[:tags]
    }
  end

  def batch_flashcard_params(item, default_category_id: nil)
    permitted_source = item.is_a?(ActionController::Parameters) ? item : ActionController::Parameters.new(item)
    p = permitted_source.permit(:front, :back, :specialtyId, :specialty_id, :tags)
    {
      front: p[:front],
      back: p[:back],
      category_id: p[:specialtyId].presence || p[:specialty_id].presence || default_category_id,
      tags: p[:tags]
    }
  end
end
