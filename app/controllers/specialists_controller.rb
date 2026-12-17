class SpecialistsController < ApplicationController
  before_action :authenticate_user!

  SPECIALIST_PROFILE_KEYS = %i[bio specialty is_verified enarm_score].freeze

  # GET /specialists
  def index
    @specialists = User.specialist
      .includes(:specialist_profile)
      .joins(:specialist_profile)
      .where(specialist_profiles: { is_verified: true })
    render json: @specialists.map { |specialist| specialist_json(specialist) }
  end

  # GET /specialists/:id
  def show
    @specialist = User.specialist.includes(:specialist_profile).find(params[:id])
    return render json: { error: "Specialist not found" }, status: :not_found unless visible_to_current_user?(@specialist)

    render json: specialist_json(@specialist)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Specialist not found" }, status: :not_found
  end

  private

  def visible_to_current_user?(specialist)
    return true if @current_user.admin? || specialist.id == @current_user.id

    specialist.specialist_profile&.is_verified? == true
  end

  def specialist_json(specialist)
    profile = specialist.specialist_profile
    {
      id: specialist.id,
      name: specialist.name,
      username: specialist.username,
      avatar: avatar_url(specialist),
      specialist_profile: profile&.slice(*SPECIALIST_PROFILE_KEYS)
    }
  end

  def avatar_url(specialist)
    value = specialist.preferences_hash["avatar"]
    value.is_a?(String) ? value : nil
  end
end
