class FlashcardsController < ApplicationController
  before_action :authenticate_user!
  before_action :set_flashcard, only: [ :show, :review ]

  # GET /flashcards
  def index
    visible_scope = Flashcard.visible_to(Current.user)
    @flashcards = apply_index_filters(visible_scope)

    if params[:page].present?
      page = @flashcards.order(:id).paginate(pagination_params(default_per_page: 24))
      return render json: paginated_json(page, :flashcards, page).merge(
        uncategorized_count: visible_scope.where(category_id: nil).count
      )
    end

    render json: @flashcards
  end

  # GET /flashcards/:id
  def show
    render json: @flashcard
  end

  # GET /flashcards/due_summary
  def due_summary
    counts = Current.user.user_flashcards
                    .due
                    .joins(:flashcard)
                    .merge(Flashcard.visible_to(Current.user))
                    .group("flashcards.category_id")
                    .count

    by_category = counts.each_with_object({}) do |(category_id, count), acc|
      acc[category_id.to_s] = count if category_id.present?
    end

    render json: {
      total_due: counts.values.sum,
      by_category: by_category
    }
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
    render json: @due_cards.as_json(include: :flashcard)
  end

  # POST /flashcards/:id/review
  def review
    user_flashcard = Current.user.user_flashcards.find_or_initialize_by(flashcard: @flashcard)
    quality = params[:quality].to_i

    if user_flashcard.review(quality)
      render json: user_flashcard
    else
      render json: user_flashcard.errors, status: :unprocessable_content
    end
  end

  private

  def apply_index_filters(scope)
    filtered = apply_category_filters(scope)
    filtered = filtered.where(status: params[:status].to_s.strip) if params[:status].present?

    if params[:q].present?
      search_term = params[:q].to_s.strip
      if search_term.present?
        pattern = "%#{ActiveRecord::Base.sanitize_sql_like(search_term.downcase)}%"
        filtered = filtered.where(
          "LOWER(flashcards.front) LIKE :pattern OR LOWER(flashcards.back) LIKE :pattern",
          pattern: pattern
        )
      end
    end

    filtered
  end

  def apply_category_filters(scope)
    return scope.where(category_id: nil) if boolean_param?(params[:uncategorized_only])
    return scope.where(category_id: params[:category_id]) if params[:category_id].present?

    if params[:category_ids].present?
      raw_ids = params[:category_ids].is_a?(Array) ? params[:category_ids] : params[:category_ids].to_s.split(",")
      parsed_ids = raw_ids.map { |id| id.to_s.strip }.reject(&:blank?).uniq
      if parsed_ids.any?
        ids = boolean_param?(params[:include_uncategorized]) ? parsed_ids + [ nil ] : parsed_ids
        return scope.where(category_id: ids)
      elsif boolean_param?(params[:include_uncategorized])
        return scope.where(category_id: nil)
      end
    end

    scope
  end

  def boolean_param?(value)
    ActiveModel::Type::Boolean.new.cast(value) == true
  end

  def set_flashcard
    @flashcard = Flashcard.visible_to(Current.user).find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "No se encontró la flashcard solicitada.", error_code: "record_not_found" }, status: :not_found
  end
end
