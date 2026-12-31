class FlashcardsController < ApplicationController
  DECK_ENROLL_BATCH_SIZE = 500
  DECK_ENROLL_MAX_CARDS = 2000

  before_action :authenticate_user!
  before_action :set_flashcard, only: [ :show, :review, :enroll ]

  # GET /flashcards
  def index
    flashcards = Flashcard.visible_to(Current.user)
    flashcards = flashcards.where(category_id: params[:category_id]) if params[:category_id].present?
    flashcards = flashcards.to_a

    user_flashcards_by_id = Current.user.user_flashcards
                                        .where(flashcard_id: flashcards.map(&:id))
                                        .pluck(:flashcard_id, :status)
                                        .to_h

    render json: flashcards.map { |card|
      card.as_json.merge(
        "enrolled" => user_flashcards_by_id.key?(card.id),
        "review_status" => user_flashcards_by_id[card.id]
      )
    }
  end

  # GET /flashcards/:id
  def show
    render json: @flashcard
  end

  # GET /flashcards/due
  def due
    visible_flashcards = Flashcard.visible_to(Current.user)
    visible_flashcards = visible_flashcards.where(category_id: params[:category_id]) if params[:category_id].present?

    @due_cards = Current.user.user_flashcards
                              .due
                              .joins(:flashcard)
                              .merge(visible_flashcards)
                              .includes(:flashcard)
    render json: @due_cards.map { |uf|
      uf.as_json(include: :flashcard).merge("interval_previews" => uf.preview_intervals)
    }
  end

  # POST /flashcards/:id/enroll
  def enroll
    existing = Current.user.user_flashcards.find_by(flashcard_id: @flashcard.id)
    if existing
      return render json: {
        enrolled: true,
        already_enrolled: true,
        flashcard_id: @flashcard.id,
        review_status: existing.status,
        user_flashcard: existing
      }
    end

    user_flashcard = Current.user.user_flashcards.create!(
      flashcard: @flashcard,
      status: "new",
      next_review: nil
    )

    render json: {
      enrolled: true,
      already_enrolled: false,
      flashcard_id: @flashcard.id,
      review_status: user_flashcard.status,
      user_flashcard: user_flashcard
    }, status: :created
  rescue ActiveRecord::RecordNotUnique
    existing = Current.user.user_flashcards.find_by!(flashcard_id: @flashcard.id)
    render json: {
      enrolled: true,
      already_enrolled: true,
      flashcard_id: @flashcard.id,
      review_status: existing.status,
      user_flashcard: existing
    }
  end

  # POST /flashcards/enroll_deck
  def enroll_deck
    category_id = params[:category_id]
    if category_id.blank?
      return render json: { error: "Debes especificar una especialidad (category_id)." }, status: :unprocessable_content
    end

    visible_scope = Flashcard.visible_to(Current.user).where(category_id: category_id)
    total_visible_count = visible_scope.count

    enrolled_scope = Current.user.user_flashcards.joins(:flashcard).merge(visible_scope)
    before_count = enrolled_scope.count

    missing_ids = visible_scope
                  .where.not(id: Current.user.user_flashcards.select(:flashcard_id))
                  .order(:id)
                  .limit(DECK_ENROLL_MAX_CARDS)
                  .pluck(:id)

    now = Time.current
    missing_ids.each_slice(DECK_ENROLL_BATCH_SIZE) do |batch_ids|
      rows = batch_ids.map do |flashcard_id|
        {
          user_id: Current.user.id,
          flashcard_id: flashcard_id,
          status: "new",
          next_review: nil,
          interval: 0,
          ease_factor: 2.5,
          repetitions: 0,
          created_at: now,
          updated_at: now
        }
      end
      UserFlashcard.insert_all(rows)
    end

    after_count = enrolled_scope.count
    enrolled_count = [ after_count - before_count, 0 ].max
    remaining_unenrolled_count = [ total_visible_count - after_count, 0 ].max

    render json: {
      category_id: category_id.to_i,
      enrolled_count: enrolled_count,
      total_visible_count: total_visible_count,
      enrolled_total_count: after_count,
      remaining_unenrolled_count: remaining_unenrolled_count
    }
  end

  # POST /flashcards/:id/review
  def review
    user_flashcard = Current.user.user_flashcards.find_or_initialize_by(flashcard: @flashcard)
    quality = params[:quality].to_i

    if user_flashcard.review(quality)
      render json: user_flashcard.as_json.merge("interval_previews" => user_flashcard.preview_intervals)
    else
      render json: user_flashcard.errors, status: :unprocessable_content
    end
  end

  private

  def set_flashcard
    @flashcard = Flashcard.visible_to(Current.user).find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "No se encontró la flashcard solicitada.", error_code: "record_not_found" }, status: :not_found
  end
end
