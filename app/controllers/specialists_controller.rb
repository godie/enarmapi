class SpecialistsController < ApplicationController
  before_action :authenticate_user!

  # GET /specialists
  def index
    @specialists = verified_specialists
    render json: @specialists.map { |specialist| specialist_json(specialist) }
  end

  # GET /specialists/:id
  def show
    @specialist = verified_specialists.find(params[:id])
    render json: specialist_json(@specialist)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Specialist not found" }, status: :not_found
  end

  private

  def verified_specialists
    User.specialist
      .joins(:specialist_profile)
      .includes(:specialist_profile)
      .where(specialist_profiles: { is_verified: true })
  end

  def specialist_json(specialist)
    profile = specialist.specialist_profile
    {
      id: specialist.id,
      name: specialist.name,
      username: specialist.username,
      role: specialist.role,
      specialist_profile: profile && {
        id: profile.id,
        specialty: profile.specialty,
        bio: profile.bio,
        enarm_score: profile.enarm_score,
        is_verified: profile.is_verified
      }
    }
  end
end
