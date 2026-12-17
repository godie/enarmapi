class UsersController < ApplicationController
  before_action :authenticate_admin!, only: %i[index destroy]
  before_action :authenticate_user!, only: %i[show update stats contributions]
  # create es publico (registro), pero si viene token de admin lo cargamos para
  # permitir :role. Un jugador o anonimo no puede auto-asignarse rol.
  before_action :set_current_user_if_present, only: :create
  before_action :set_user, only: %i[show update destroy]

  # GET /users
  def index
    users = User.order(id: :desc)
    if params[:q].present?
      query = "%#{params[:q].to_s.strip.downcase}%"
      users = users.where("LOWER(name) LIKE :q OR LOWER(email) LIKE :q OR LOWER(username) LIKE :q", q: query)
    end
    users = users.paginate(pagination_params(default_per_page: 20))

    render json: {
      current_page: users.current_page,
      per_page: users.per_page,
      total_entries: users.total_entries,
      users: users.map { |user| public_user_json(user) }
    }
  end

  # GET /users/1
  def show
    if @current_user.admin? || @user.id == @current_user.id
      render json: user_json(@user)
    else
      render json: { error: "No autorizado" }, status: :unauthorized
    end
  end

  # POST /users (Registro)
  def create
    if User.exists?(email: user_params[:email])
      render json: { error: "Ese correo ya está registrado" }, status: :conflict
      return
    end

    @user = User.new(user_params)

    if @user.save
      render json: user_json(@user), status: :created
    else
      render json: @user.errors, status: :unprocessable_entity
    end
  end

  # PATCH/PUT /users/1
  def update
    if @current_user.admin? || @user.id == @current_user.id
      if @user.update(user_params)
        render json: user_json(@user)
      else
        render json: @user.errors, status: :unprocessable_entity
      end
    else
      render json: { error: "No autorizado" }, status: :unauthorized
    end
  end

  # DELETE /users/1
  def destroy
    @user.destroy!
  end

  # POST /login
  def login
    login_value = params[:email].to_s.strip.downcase
    user = User.find_by("lower(email) = ?", login_value) || User.find_by("lower(username) = ?", login_value)

    if user&.authenticate(params[:password])
      render json: user_json(user), status: :ok
    else
      render json: { error: "Credenciales inválidas" }, status: :unauthorized
    end
  end

  # GET /users/me/stats
  def stats
    render json: @current_user.stats.merge(total_points: @current_user.total_points)
  end

  # GET /users/me/contributions - clinical cases contributed by the current user
  def contributions
    cases = @current_user.clinical_cases.includes(:category).order(created_at: :desc)
    render json: {
      contributions: cases.map { |c|
        {
          id: c.id,
          name: c.name,
          description: c.description,
          status: c.status,
          category_name: c.category&.name,
          # El autor ve por que se rechazo su contribucion (ver enarmapi#190).
          rejection_reason: c.rejection_reason,
          created_at: c.created_at
        }
      }
    }
  end

  # POST /google_login
  # Params: { google_id_token: "<token from Google>" } or { id_token: "<token from Google>" }
  # The token is verified server-side using Google's public keys.
  def google_login
    # Accept both google_id_token (new format) and id_token (from frontend @react-oauth/google)
    google_token = params[:google_id_token] || params[:id_token] || params.dig(:user, :google_id_token) || params.dig(:user, :id_token)

    if google_token.blank?
      render json: { error: "google_id_token (o id_token) es requerido para autenticación con Google." }, status: :bad_request
      return
    end

    verify_google_token_and_authenticate(google_token)
  rescue Auth::GoogleIdTokenVerificationService::TokenVerificationError => e
    Rails.logger.warn "Google token verification failed: #{e.message}"
    render json: { error: "Token de Google inválido: #{e.message}" }, status: :unauthorized
  rescue StandardError => e
    Rails.logger.error "Google login error: #{e.class} - #{e.message}"
    render json: { error: "Error en autenticación con Google" }, status: :internal_server_error
  end

  # POST /facebook_login
  # Params: { facebook_access_token: "<token from Facebook>" }
  # The token is verified server-side using Facebook Graph API.
  def facebook_login
    facebook_token = params[:facebook_access_token] || params[:access_token] || params.dig(:user, :facebook_access_token) || params.dig(:user, :access_token)

    if facebook_token.blank?
      render json: { error: "facebook_access_token es requerido para autenticación con Facebook." }, status: :bad_request
      return
    end

    verify_facebook_token_and_authenticate(facebook_token)
  rescue Auth::FacebookTokenVerificationService::TokenVerificationError => e
    Rails.logger.warn "Facebook token verification failed: #{e.message}"
    render json: { error: "Token de Facebook inválido: #{e.message}" }, status: :unauthorized
  rescue StandardError => e
    Rails.logger.error "Facebook login error: #{e.class} - #{e.message}"
    render json: { error: "Error en autenticación con Facebook" }, status: :internal_server_error
  end

  private

  # Carga @current_user solo si el token es valido; nunca corta la peticion
  # (create es publico). Un token invalido, ausente o de jugador deja
  # @current_user nil, asi nadie se auto-asigna rol al registrarse.
  def set_current_user_if_present
    token = decoded_token
    user_id = token[:user_id] || token[:player_id]
    @current_user = User.find_by(id: user_id) if user_id
    @current_user = nil unless @current_user&.admin?
  end

  def set_user
    @user = User.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Usuario no encontrado" }, status: :not_found
  end

  # Los ids de proveedor social se asignan solo desde el login social.
  # Claves de preferences que el front manda. Se permiten explicitamente (no
  # permit! abierto); las desconocidas del request se descartan y las ya
  # guardadas que no vienen en el request se conservan (merge). Ver enarmapi#161.
  PREFERENCE_KEYS = %w[priority_category_id exam_year specialties theme specialty avatar].freeze
  PREFERENCE_INT_KEYS = %w[priority_category_id exam_year].freeze

  def user_params
    permitted = [ :username, :email, :password, :password_confirmation, :name ]
    permitted << :role if @current_user&.admin?
    attrs = params.require(:user).permit(permitted)

    if params.dig(:user, :preferences).present?
      attrs[:preferences] = (@user&.preferences_hash || {}).merge(normalized_preferences)
    end

    attrs
  end

  def normalized_preferences
    raw = params.require(:user).permit(
      preferences: [ :priority_category_id, :exam_year, :theme, :specialty, :avatar, { specialties: [] } ]
    )[:preferences].to_h.slice(*PREFERENCE_KEYS)

    PREFERENCE_INT_KEYS.each { |key| raw[key] = raw[key].to_i if raw[key].present? }
    raw["specialties"] = Array(raw["specialties"]).map(&:to_i) if raw.key?("specialties")
    raw
  end

  def user_json(user)
    token = JsonWebToken.encode(user_id: user.id, player_id: user.id)
    {
      id: user.id,
      name: user.name,
      email: user.email,
      username: user.username,
      role: user.role,
      preferences: user.preferences_hash,
      token: token
    }
  end

  # Vista publica de un usuario: nunca incluye password_digest ni los ids de
  # proveedor social. Ver enarmapi#135.
  def public_user_json(user)
    {
      id: user.id,
      name: user.name,
      email: user.email,
      username: user.username,
      role: user.role,
      created_at: user.created_at
    }
  end

  def verify_google_token_and_authenticate(google_token)
    user_info = Auth::GoogleIdTokenVerificationService.new.verify(google_token)

    unless user_info[:email_verified]
      render json: { error: "Email no verificado por Google" }, status: :unauthorized
      return
    end

    find_or_create_social_user(user_info, provider_field: :google_id)
  end

  # No email_verified gate here on purpose: Facebook only returns the email when
  # the user granted it (and it is verified); gating would break login for users
  # who deny the email permission, who still log in via facebook_id.
  def verify_facebook_token_and_authenticate(facebook_token)
    user_info = Auth::FacebookTokenVerificationService.new.verify(facebook_token)
    find_or_create_social_user(user_info, provider_field: :facebook_id)
  end

  def find_or_create_social_user(user_info, provider_field:)
    provider_id = user_info[provider_field]
    if provider_id.blank?
      render json: { error: "Identificador de proveedor inválido." }, status: :unauthorized
      return
    end

    user = User.find_by(provider_field => provider_id)

    if user
      render json: user_json(user), status: :ok
      return
    end

    if user_info[:email_verified]
      normalized_email = user_info[:email].to_s.strip.downcase
      user = User.find_by("lower(email) = ?", normalized_email) if normalized_email.present?

      if user
        link_verified_social_user(user, provider_field, provider_id)
        return
      end
    end

    attributes = {
      email: user_info[:email],
      name: user_info[:name],
      role: :player,
      provider_field => provider_id
    }
    attributes[:email_verified_at] = Time.current if user_info[:email_verified]
    user = User.new(attributes)
    user.password = SecureRandom.hex(10)

    if user.save
      render json: user_json(user), status: :created
    else
      render json: user.errors, status: :unprocessable_entity
    end
  rescue ActiveRecord::RecordNotUnique
    render json: { error: "Esta cuenta o perfil de proveedor ya está vinculado." }, status: :conflict
  end

  def link_verified_social_user(user, provider_field, provider_id)
    unless user.email_verified?
      render json: {
        error: "Ya existe una cuenta con este correo sin verificar. Inicia sesión con tu contraseña o restablece tu contraseña para verificar tu correo."
      }, status: :conflict
      return
    end

    if user[provider_field].present? && user[provider_field] != provider_id
      render json: {
        error: "Esta cuenta ya está vinculada a otro perfil de este proveedor."
      }, status: :conflict
      return
    end

    if user[provider_field].blank? && !user.update(provider_field => provider_id)
      render json: {
        error: "No se pudo vincular la cuenta con el proveedor.",
        errors: user.errors.full_messages
      }, status: :unprocessable_entity
      return
    end

    render json: user_json(user), status: :ok
  end
end
