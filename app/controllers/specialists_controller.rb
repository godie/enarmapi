class SpecialistsController < ApplicationController
  before_action :authenticate_user!

  # Lista blanca explicita: no serializar el modelo completo; cualquier campo
  # nuevo se agrega aqui a proposito.
  SPECIALIST_KEYS = %i[id name username].freeze
  SPECIALIST_PROFILE_KEYS = %i[bio specialty is_verified enarm_score].freeze

  # GET /specialists
  def index
    @specialists = User.specialist.joins(:specialist_profile).where(specialist_profiles: { is_verified: true })
    render json: @specialists.map { |specialist| specialist_json(specialist) }
  end

  # GET /specialists/:id
  def show
    @specialist = User.specialist.find(params[:id])
    render json: specialist_json(@specialist)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Specialist not found" }, status: :not_found
  end

  private

  def specialist_json(specialist)
    profile = specialist.specialist_profile
    {
      id: specialist.id,
      name: specialist.name,
      username: specialist.username,
      # User no tiene columna avatar; vive en preferences (ver V2UsersController).
      avatar: specialist.preferences_hash["avatar"],
      specialist_profile: profile && profile.slice(*SPECIALIST_PROFILE_KEYS)
    }
  end
end
