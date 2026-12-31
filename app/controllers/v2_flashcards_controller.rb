class V2FlashcardsController < ApplicationController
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
          category: uf.flashcard.category&.name || "General",
          interval_previews: uf.preview_intervals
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
end
