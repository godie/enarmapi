class UsersController < ApplicationController
  before_action :authenticate_admin!, only: %i[index destroy]
  before_action :authenticate_user!, only: %i[show update stats contributions change_password change_username]

  # Registrado DESPUES de authenticate_user!: Current.user ya esta cargado y
  # el limite de cambio de clave se aplica por usuario autenticado.
  rate_limit to: 5, within: 1.minute, only: :change_password, name: "change_password",
    store: RATE_LIMIT_STORE_PROXY, by: -> { Current.user&.id }, with: RATE_LIMIT_RESPONSE
  # login: compuesto IP + SHA256(email) + tope por IP (evita DoS de cuenta y NAT).
  rate_limit to: 10, within: 1.minute, only: :login, name: "users_login_composite",
    store: RATE_LIMIT_STORE_PROXY,
    by: -> { "#{request.remote_ip}:#{ApplicationController.digest_identifier(params[:email].to_s.strip.downcase)}" },
    with: RATE_LIMIT_RESPONSE
  rate_limit to: 60, within: 1.minute, only: :login, name: "users_login_ip",
    store: RATE_LIMIT_STORE_PROXY, by: -> { request.remote_ip }, with: RATE_LIMIT_RESPONSE
  # OAuth no recibe email: se limita por SHA256(token) y con tope generoso por IP
  # para no bloquear a usuarios distintos detras de un NAT compartido.
  rate_limit to: 10, within: 1.minute, only: %i[google_login facebook_login],
    name: "social_login_token", store: RATE_LIMIT_STORE_PROXY,
    by: -> {
      nested = nested_user_params
      raw = params[:google_id_token] || params[:id_token] ||
            params[:facebook_access_token] || params[:access_token] ||
            (nested && (nested[:google_id_token] || nested[:id_token] ||
                        nested[:facebook_access_token] || nested[:access_token]))
      raw.present? ? "tok:#{ApplicationController.digest_identifier(raw)}" : "ip:#{request.remote_ip}"
    },
    with: RATE_LIMIT_RESPONSE
  rate_limit to: 60, within: 1.minute, only: %i[google_login facebook_login],
    name: "social_login_ip", store: RATE_LIMIT_STORE_PROXY,
    by: -> { request.remote_ip }, with: RATE_LIMIT_RESPONSE
  # create es publico (registro), pero si viene token de admin lo cargamos para
  # permitir :role. Un jugador o anonimo no puede auto-asignarse rol.
  before_action :set_current_user_if_present, only: :create
  # Registro publico: compuesto IP + SHA256(email) + tope por IP. Registrado
  # DESPUES de set_current_user_if_present para eximir creaciones de admin.
  rate_limit to: 5, within: 15.minutes, only: :create, name: "users_create_composite",
    store: RATE_LIMIT_STORE_PROXY,
    by: -> {
      nested = nested_user_params
      raw_email = nested[:email]
      email = raw_email.is_a?(String) ? raw_email.strip.downcase : ""
      email.present? ? "#{request.remote_ip}:#{ApplicationController.digest_identifier(email)}" : "ip:#{request.remote_ip}"
    },
    with: RATE_LIMIT_RESPONSE,
    unless: -> { Current.user&.admin? }
  rate_limit to: 10, within: 15.minutes, only: :create, name: "users_create_ip",
    store: RATE_LIMIT_STORE_PROXY,
    by: -> { request.remote_ip },
    with: RATE_LIMIT_RESPONSE,
    unless: -> { Current.user&.admin? }
  before_action :set_user, only: %i[show update destroy]

  # GET /users
  def index
    users = User.order(id: :desc)
    if params[:role].present?
      role = params[:role].to_s.strip.downcase
      unless User.roles.key?(role)
        return render json: { error: "Rol inválido" }, status: :bad_request
      end

      users = users.where(role: role)
    end
    if params[:q].present?
      query = "%#{params[:q].to_s.strip.downcase}%"
      users = users.where("LOWER(name) LIKE :q OR LOWER(email) LIKE :q OR LOWER(username) LIKE :q", q: query)
    end
    users = users.paginate(pagination_params(default_per_page: 20))

    render json: paginated_json(users, :users, users.map { |user| public_user_json(user) })
  end

  # GET /users/1
  def show
    if Current.user.admin? || @user.id == Current.user.id
      render json: user_json(@user)
    else
      render json: { error: "No autorizado" }, status: :unauthorized
    end
  end

  # POST /users (Registro)
  def create
    unless params[:user].is_a?(ActionController::Parameters)
      render json: { error: "Parámetros de usuario inválidos" }, status: :bad_request
      return
    end

    attrs = user_params

    raw_password = params.dig(:user, :password)
    raw_confirmation = params.dig(:user, :password_confirmation)
    unless valid_registration_password_input?(raw_password, raw_confirmation)
      render json: {
        error: "La contraseña es obligatoria y debe ser un texto válido",
        error_code: "validation_failed",
        field_errors: registration_password_field_errors(raw_password, raw_confirmation)
      }, status: :unprocessable_content
      return
    end

    normalized_email = attrs[:email].to_s.strip.downcase
    if normalized_email.present? && User.where("lower(email) = ?", normalized_email).exists?
      render json: {
        error: "Ese correo ya está registrado",
        error_code: "email_taken",
        field_errors: { email: "email_taken" }
      }, status: :conflict
      return
    end

    @user = User.new(attrs)

    if @user.save
      render json: user_json(@user, include_token: Current.user.nil?), status: :created
    else
      field_errors = build_field_errors(@user.errors)
      render json: @user.errors.as_json.merge(
        errors: @user.errors.as_json,
        error_code: primary_error_code(field_errors),
        field_errors: field_errors
      ), status: :unprocessable_content
    end
  end

  # PATCH/PUT /users/1
  def update
    if Current.user.admin? || @user.id == Current.user.id
      # Toda autoedicion (incluso la de un admin) requiere los endpoints dedicados
      # para contrasena/correo/username. El admin solo puede editar a OTROS por
      # aqui. Ver enarmapi#200.
      if @user.id == Current.user.id
        attempted = user_params.keys.map(&:to_sym) & %i[password password_confirmation email username]
        if attempted.any?
          return render json: {
            error: "Usa POST /users/me/password y PATCH /users/me/username para cambiar esos datos"
          }, status: :forbidden
        end
      end

      if @user.update(user_params)
        render json: user_json(@user)
      else
        render json: @user.errors, status: :unprocessable_content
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
      render json: user_json(user, include_token: true), status: :ok
    else
      render json: { error: "Credenciales inválidas", error_code: "invalid_credentials" }, status: :unauthorized
    end
  end

  # GET /users/me/stats
  def stats
    render json: Current.user.stats.merge(total_points: Current.user.total_points)
  end

  # GET /users/me/contributions - clinical cases and questions contributed by the current user
  def contributions
    cases = Current.user.clinical_cases
      .includes(:category, { image_attachment: :blob }, { questions: :answers })
      .order(created_at: :desc)
    questions = Question.where(user_id: Current.user.id)
      .includes(:clinical_case, :answers)
      .order(created_at: :desc)
    render json: {
      contributions: cases.map { |c|
        {
          id: c.id,
          name: c.name,
          description: c.description,
          status: c.status,
          category_id: c.category_id,
          category_name: c.category&.name,
          image_url: c.image.attached? ? api_blob_url(c.image) : nil,
          # El autor ve sus preguntas, respuestas y perlas para poder corregir
          # y reenviar casos rechazados sin perder su trabajo. Las preguntas
          # aportadas por otros usuarios al caso no se exponen aqui; las
          # preguntas originales sin autor registrado (casos antiguos) sí.
          questions: c.questions.sort_by(&:id).select { |q| q.user_id == Current.user.id || q.user_id.nil? }.map { |q|
            {
              id: q.id,
              text: q.text,
              answers: q.answers.sort_by(&:id).map { |a|
                {
                  id: a.id,
                  text: a.text,
                  is_correct: a.is_correct,
                  description: a.description
                }
              }
            }
          },
          # El autor ve por que se rechazo su contribucion (ver enarmapi#190).
          rejection_reason: c.rejection_reason,
          created_at: c.created_at
        }
      },
      question_contributions: questions.map { |q|
        {
          id: q.id,
          question_text: q.text,
          clinical_case_id: q.clinical_case_id,
          # La propiedad de una pregunta no autoriza leer el titulo del caso
          # padre: solo cuando el caso es visible (publicado o propio).
          clinical_case_name: q.clinical_case && visible_to_current_user?(q.clinical_case) ? q.clinical_case.name : nil,
          answers: q.answers.sort_by(&:id).map(&:text),
          status: q.status,
          rejection_reason: q.rejection_reason,
          created_at: q.created_at
        }
      }
    }
  end

  # POST /users/me/password
  # Body: { current_password, password, password_confirmation }
  # Cambia la contrasena del usuario autenticado. No devuelve token ni datos
  # sensibles. Ver enarmapi#200.
  def change_password
    current_password = params[:current_password]
    new_password = params[:password]
    confirmation = params[:password_confirmation]

    # Sin coerciones: numeros/arrays/hashes no son contrasenas validas. bcrypt
    # tampoco acepta NUL bytes: se rechazan antes de hashear (evita 500).
    inputs = [ current_password, new_password, confirmation ].compact
    unless current_password.is_a?(String) && new_password.is_a?(String) &&
           (confirmation.nil? || confirmation.is_a?(String)) &&
           inputs.none? { |value| value.include?("\0") }
      invalid_fields = {}
      unless current_password.is_a?(String) && !current_password.include?("\0")
        invalid_fields[:current_password] = "current_password_invalid"
      end
      unless new_password.is_a?(String) && !new_password.include?("\0")
        invalid_fields[:password] = "password_invalid"
      end
      if !confirmation.nil? && (!confirmation.is_a?(String) || confirmation.include?("\0"))
        invalid_fields[:password_confirmation] = "password_invalid"
      end
      return render json: {
        error: "Datos de contrasena invalidos",
        error_code: "validation_failed",
        field_errors: invalid_fields
      }, status: :unprocessable_content
    end
    if new_password.blank?
      return render json: {
        error: "La nueva contrasena es obligatoria",
        error_code: "validation_failed",
        field_errors: { password: "password_required" }
      }, status: :unprocessable_content
    end
    unless confirmation == new_password
      return render json: {
        errors: { password_confirmation: [ "no coincide" ] },
        error_code: "validation_failed",
        field_errors: { password_confirmation: "password_confirmation_mismatch" }
      }, status: :unprocessable_content
    end
    # bcrypt solo usa los primeros 72 bytes; rechazar entradas mas largas.
    if new_password.bytesize > 72
      return render json: {
        error: "La contrasena no puede superar los 72 bytes",
        error_code: "validation_failed",
        field_errors: { password: "password_too_long" }
      }, status: :unprocessable_content
    end

    result = nil
    Current.user.with_lock do
      # Recargar dentro de la transaccion: otra peticion pudo cambiar la clave.
      Current.user.reload
      unless Current.user.authenticate(current_password)
        result = {
          status: :forbidden,
          body: {
            error: "La contrasena actual no es correcta",
            error_code: "current_password_incorrect",
            field_errors: { current_password: "current_password_incorrect" }
          }
        }
        next
      end
      if new_password == current_password
        result = {
          status: :unprocessable_content,
          body: {
            error: "La nueva contrasena debe ser distinta de la actual",
            error_code: "password_same_as_current",
            field_errors: { password: "password_same_as_current" }
          }
        }
        next
      end

      Current.user.password = new_password
      Current.user.password_confirmation = confirmation
      if Current.user.save
        # Se conservan las claves anteriores y solo se agrega un JWT nuevo con
        # la version actualizada para que el cliente no quede desautenticado.
        fresh_token = JsonWebToken.encode(
          user_id: Current.user.id, player_id: Current.user.id, ver: Current.user.token_version
        )
        result = { status: :ok, body: { message: "Contrasena actualizada", token: fresh_token } }
      else
        result = {
          status: :unprocessable_content,
          body: {
            errors: Current.user.errors.full_messages,
            error_code: "validation_failed",
            field_errors: build_field_errors(Current.user.errors)
          }
        }
      end
    end
    render json: result[:body], status: result[:status]
  end

  # PATCH /users/me/username
  # Body: { username }. Una vez cada 30 dias. Ver enarmapi#200.
  def change_username
    requested = params[:username]
    unless requested.is_a?(String)
      return render json: {
        error: "Username invalido",
        error_code: "username_invalid",
        field_errors: { username: "username_invalid" }
      }, status: :unprocessable_content
    end
    username = requested.strip

    unless User::USERNAME_REGEX.match?(username)
      return render json: {
        errors: { username: [ "debe tener entre 3 y 30 caracteres (letras, numeros, _ y .)" ] },
        error_code: "username_invalid",
        field_errors: { username: "username_invalid" }
      }, status: :unprocessable_content
    end

    result = nil
    Current.user.with_lock do
      # Recargar dentro de la transaccion: solo un cambio gana la carrera.
      Current.user.reload
      if username.casecmp?(Current.user.username.to_s)
        # No cambio real: no consumir el cooldown.
        result = { status: :ok, body: username_response }
        next
      end
      unless Current.user.username_changeable?
        result = {
          status: :unprocessable_content,
          body: {
            error: "El username solo se puede cambiar cada 30 dias",
            error_code: "username_cooldown",
            next_change_at: Current.user.username_changeable_at.iso8601,
            field_errors: { username: "username_cooldown" }
          }
        }
        next
      end
      Current.user.username = username
      Current.user.username_changed_at = Time.current
      if Current.user.save
        result = { status: :ok, body: username_response }
      else
        field_errors = build_field_errors(Current.user.errors)
        result = {
          status: :unprocessable_content,
          body: {
            errors: Current.user.errors.full_messages,
            error_code: primary_error_code(field_errors),
            field_errors: field_errors
          }
        }
      end
    end
    render json: result[:body], status: result[:status]
  rescue ActiveRecord::RecordNotUnique
    render json: {
      errors: { username: [ "ya esta en uso" ] },
      error_code: "username_taken",
      field_errors: { username: "username_taken" }
    }, status: :unprocessable_content
  end

  # POST /google_login
  # Params: { google_id_token: "<token from Google>" } or { id_token: "<token from Google>" }
  # The token is verified server-side using Google's public keys.
  def google_login
    # Accept both google_id_token (new format) and id_token (from frontend @react-oauth/google)
    nested = nested_user_params
    google_token = params[:google_id_token] || params[:id_token] || nested[:google_id_token] || nested[:id_token]

    if google_token.blank?
      render json: { error: "Falta el token de autenticación de Google.", error_code: "google_token_required" }, status: :bad_request
      return
    end

    verify_google_token_and_authenticate(google_token)
  rescue Auth::GoogleIdTokenVerificationService::TokenVerificationError => e
    Rails.logger.warn "Google token verification failed: #{e.message}"
    render json: { error: "El token de Google no es válido.", error_code: "google_token_invalid" }, status: :unauthorized
  rescue StandardError => e
    Rails.logger.error "Google login error: #{e.class} - #{e.message}"
    render json: { error: "Error en autenticación con Google", error_code: "internal_error" }, status: :internal_server_error
  end

  # POST /facebook_login
  # Params: { facebook_access_token: "<token from Facebook>" }
  # The token is verified server-side using Facebook Graph API.
  def facebook_login
    nested = nested_user_params
    facebook_token = params[:facebook_access_token] || params[:access_token] || nested[:facebook_access_token] || nested[:access_token]

    if facebook_token.blank?
      render json: { error: "Falta el token de autenticación de Facebook.", error_code: "facebook_token_required" }, status: :bad_request
      return
    end

    verify_facebook_token_and_authenticate(facebook_token)
  rescue Auth::FacebookTokenVerificationService::TokenVerificationError => e
    Rails.logger.warn "Facebook token verification failed: #{e.message}"
    render json: { error: "El token de Facebook no es válido.", error_code: "facebook_token_invalid" }, status: :unauthorized
  rescue StandardError => e
    Rails.logger.error "Facebook login error: #{e.class} - #{e.message}"
    render json: { error: "Error en autenticación con Facebook", error_code: "internal_error" }, status: :internal_server_error
  end

  private

  # user puede llegar como cadena en requests malformados: solo se indexa
  # cuando es un objeto de parametros. Ver enarmapi#258.
  def nested_user_params
    params[:user].is_a?(ActionController::Parameters) ? params[:user] : {}
  end

  def valid_registration_password_input?(password, confirmation)
    return false unless password.is_a?(String) && password.present? && !password.include?("\0")
    return false unless confirmation.nil? || (confirmation.is_a?(String) && !confirmation.include?("\0"))

    true
  end

  def registration_password_field_errors(password, confirmation)
    invalid_fields = {}
    if password.nil? || (password.is_a?(String) && password.blank?)
      invalid_fields[:password] = "password_required"
    elsif !password.is_a?(String) || password.include?("\0")
      invalid_fields[:password] = "password_invalid"
    end

    if !confirmation.nil? && (!confirmation.is_a?(String) || confirmation.include?("\0"))
      invalid_fields[:password_confirmation] = "password_invalid"
    end

    invalid_fields
  end

  PRIMARY_ERROR_CODES = %w[
    username_taken
    username_invalid
    email_taken
    email_invalid
    password_too_short
  ].freeze

  def build_field_errors(errors)
    errors.attribute_names.each_with_object({}) do |attribute, mapped|
      mapped[attribute.to_s] = field_error_code_for(attribute, errors)
    end
  end

  def field_error_code_for(attribute, errors)
    case attribute.to_sym
    when :username
      errors.of_kind?(:username, :taken) ? "username_taken" : "username_invalid"
    when :email
      errors.of_kind?(:email, :taken) ? "email_taken" : "email_invalid"
    when :password
      if errors.of_kind?(:password, :too_short)
        "password_too_short"
      elsif errors.of_kind?(:password, :blank)
        "password_required"
      elsif errors.where(:password).any? { |err| err.type == :too_long || err.message.to_s.include?("72 bytes") }
        "password_too_long"
      else
        "password_invalid"
      end
    when :password_confirmation
      "password_confirmation_mismatch"
    else
      "validation_failed"
    end
  end

  def primary_error_code(field_errors)
    codes = field_errors.values.uniq
    return codes.first if codes.size == 1 && PRIMARY_ERROR_CODES.include?(codes.first)

    "validation_failed"
  end

  def username_response
    {
      username: Current.user.username,
      username_changed_at: Current.user.username_changed_at&.iso8601,
      username_changeable_at: Current.user.username_changeable_at&.iso8601
    }
  end

  # El jugador solo ve un caso si esta publicado o es el autor; el admin ve todos.
  def visible_to_current_user?(clinical_case)
    return true if Current.user.admin?

    clinical_case.published? || clinical_case.user_id == Current.user.id
  end

  # Carga Current.user solo si el token es valido; nunca corta la peticion
  # (create es publico). Un token invalido, ausente o de jugador deja
  # Current.user nil, asi nadie se auto-asigna rol al registrarse.
  def set_current_user_if_present
    Current.user = nil
    candidate = user_from_token
    Current.user = candidate if candidate&.admin?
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
    permitted << :role if Current.user&.admin?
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

  def user_json(user, include_token: false)
    payload = {
      id: user.id,
      name: user.name,
      email: user.email,
      username: user.username,
      # Cuando se puede volver a cambiar el username (nil = se puede ya).
      username_changed_at: user.username_changed_at&.iso8601,
      username_changeable_at: user.username_changeable_at&.iso8601,
      role: user.role,
      preferences: user.preferences_hash
    }
    payload[:token] = JsonWebToken.encode(user_id: user.id, player_id: user.id, ver: user.token_version) if include_token
    payload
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
      email_verified: user.email_verified?,
      email_verified_at: user.email_verified_at,
      created_at: user.created_at
    }
  end

  # Contract: Auth::GoogleIdTokenVerificationService sets email_verified: true
  # only when the verified ID token includes a non-blank email and strictly
  # boolean email_verified == true. Reject unverified Google emails outright.
  def verify_google_token_and_authenticate(google_token)
    user_info = Auth::GoogleIdTokenVerificationService.new.verify(google_token)

    unless user_info[:email_verified]
      render json: { error: "Email no verificado por Google" }, status: :unauthorized
      return
    end

    find_or_create_social_user(user_info, provider_field: :google_id)
  end

  # Contract: Auth::FacebookTokenVerificationService sets email_verified: true
  # only when the debugged token has the `email` scope and Graph API `/me`
  # returns a non-blank primary email. No email_verified gate here on purpose:
  # users who deny the `email` permission get email_verified: false and a
  # synthetic `@facebook.local` address, so they still log in via facebook_id
  # without email auto-linking or marking email_verified_at.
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
      render json: user_json(user, include_token: true), status: :ok
      return
    end

    if user_info[:email_verified]
      normalized_email = user_info[:email].to_s.strip.downcase
      user = User.find_by("lower(email) = ?", normalized_email) if normalized_email.present?

      if user
        link_verified_social_user(user, provider_field, provider_id, normalized_email)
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
      render json: user_json(user, include_token: true), status: :created
    else
      render json: user.errors, status: :unprocessable_content
    end
  rescue ActiveRecord::RecordNotUnique
    render json: { error: "Esta cuenta o perfil de proveedor ya está vinculado." }, status: :conflict
  end

  def link_verified_social_user(user, provider_field, provider_id, normalized_email)
    status = nil

    user.with_lock do
      unless user.email.to_s.strip.downcase == normalized_email
        status = :conflict
        next
      end

      unless user.email_verified?
        status = :unverified
        next
      end

      current_provider_id = user[provider_field]
      if current_provider_id.present? && current_provider_id != provider_id
        status = :provider_conflict
        next
      end

      if current_provider_id.blank?
        status = user.update(provider_field => provider_id) ? :ok : :unprocessable
      else
        status = :ok
      end
    end

    case status
    when :ok
      render json: user_json(user, include_token: true), status: :ok
    when :unverified
      render json: {
        error: "Ya existe una cuenta con este correo sin verificar. Inicia sesión con tu contraseña o restablece tu contraseña para verificar tu correo."
      }, status: :conflict
    when :provider_conflict
      render json: {
        error: "Esta cuenta ya está vinculada a otro perfil de este proveedor."
      }, status: :conflict
    when :conflict
      render json: {
        error: "Esta cuenta o perfil de proveedor ya está vinculado."
      }, status: :conflict
    when :unprocessable
      render json: {
        error: "No se pudo vincular la cuenta con el proveedor.",
        errors: user.errors.full_messages
      }, status: :unprocessable_content
    end
  end
end
