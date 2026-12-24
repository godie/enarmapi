class SpecialistsController < ApplicationController
  before_action :require_specialists_enabled!
  before_action :authenticate_user!

  # Lista blanca explicita: no serializar el modelo completo; cualquier campo
  # nuevo se agrega aqui a proposito.
  SPECIALIST_KEYS = %i[id name username].freeze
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
  # Un especialista no verificado es privado: solo lo ve un admin o el propio
  # especialista. Para el resto responde 404 (no revelar que existe).
  def show
    @specialist = User.specialist.includes(:specialist_profile).find(params[:id])
    return render json: { error: "No se encontró el especialista solicitado.", error_code: "record_not_found" }, status: :not_found unless visible_to_current_user?(@specialist)

    render json: specialist_json(@specialist)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "No se encontró el especialista solicitado.", error_code: "record_not_found" }, status: :not_found
  end

  private

  def require_specialists_enabled!
    resolve_current_user!
    return if FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: Current.user)

    render json: { error: "No se encontró el especialista solicitado.", error_code: "record_not_found" },
           status: :not_found
  end

  def visible_to_current_user?(specialist)
    return true if Current.user.admin? || specialist.id == Current.user.id

    specialist.specialist_profile&.is_verified? == true
  end

  def specialist_json(specialist)
    profile = specialist.specialist_profile
    {
      id: specialist.id,
      name: specialist.name,
      username: specialist.username,
      avatar: avatar_url(specialist),
      specialist_profile: profile && profile.slice(*SPECIALIST_PROFILE_KEYS)
    }
  end

  # Solo una URL (string) o null. Un valor legado de otro tipo (hash/array) se
  # descarta en vez de exponer subclaves.
  def avatar_url(specialist)
    value = specialist.preferences_hash["avatar"]
    value.is_a?(String) ? value : nil
  end
end
