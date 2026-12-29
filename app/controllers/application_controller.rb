class ApplicationController < ActionController::API
  include SetCurrentRequestDetails

  class RateLimitStoreProxy
    def initialize(controller_class)
      @controller_class = controller_class
    end

    def increment(...)
      current_store.increment(...)
    end

    def method_missing(method, *args, **kwargs, &block)
      current_store.public_send(method, *args, **kwargs, &block)
    end

    def respond_to_missing?(method, include_private = false)
      current_store.respond_to?(method, include_private) || super
    end

    private

    def current_store
      @controller_class.rate_limit_store || Rails.cache
    end
  end

  # En produccion WEB_CONCURRENCY=2: Rails.cache usa memory_store por proceso,
  # por lo que los contadores de rate_limit son aproximados (no globales entre
  # workers). El rate_limit de #192 (contribucion de preguntas) sobre Rails.cache
  # comparte esta misma limitacion. Para limites exactos, store compartido.
  class_attribute :rate_limit_store, default: nil
  RATE_LIMIT_STORE_PROXY = RateLimitStoreProxy.new(self)
  RATE_LIMIT_RESPONSE = -> {
    response.set_header("Retry-After", "60")
    render json: { error: "Demasiados intentos. Intenta de nuevo más tarde.", error_code: "rate_limited" }, status: :too_many_requests
  }

  # Nunca poner emails ni tokens en claro en las claves del store de cache.
  def self.digest_identifier(value)
    Digest::SHA256.hexdigest(value.to_s)
  end

  # Orden importante: Rails busca el handler MAS RECIENTE declarado primero.
  # StandardError va primero para que los handlers especificos de abajo ganen.
  rescue_from StandardError, with: :render_internal_error

  rescue_from ActionController::ParameterMissing do |exception|
    Rails.logger.warn("#{self.class}##{action_name}: #{exception.class} - #{exception.message}")
    render json: { error: "Faltan datos requeridos en la solicitud.", error_code: "parameter_missing" }, status: :bad_request
  end

  FRONTEND_ORIGIN_UNAVAILABLE_ERROR = "Servicio temporalmente no disponible".freeze

  rescue_from ActiveRecord::RecordNotFound, with: :render_not_found

  rescue_from ActiveRecord::ValueTooLong, with: :render_value_too_long

  rescue_from FrontendUrl::InvalidOrigin, with: :render_frontend_origin_unavailable

  # Los 500 deben devolver JSON: el frontend distingue el error del servidor
  # de un fallo de red. El detalle se queda en el log, no en la respuesta.
  # Ver enarmapi#141.
  def render_internal_error(exception)
    Rails.logger.error("#{self.class}##{action_name}: #{exception.class} - #{exception.message}")
    render json: { error: "Error interno del servidor", error_code: "internal_error" }, status: :internal_server_error
  end

  def render_not_found(exception)
    Rails.logger.warn("#{self.class}##{action_name}: #{exception.class} - #{exception.message}")
    render json: { error: "No se encontró el recurso solicitado.", error_code: "record_not_found" }, status: :not_found
  end

  def render_value_too_long(exception)
    Rails.logger.warn("#{self.class}##{action_name}: #{exception.class} - #{exception.message}")
    render json: {
      error: "Uno de los campos excede la longitud máxima permitida.",
      error_code: "validation_failed"
    }, status: :unprocessable_content
  end

  def render_frontend_origin_unavailable(_exception)
    Rails.logger.error("#{self.class}##{action_name}: Invalid APP_URL configuration")
    render json: { error: FRONTEND_ORIGIN_UNAVAILABLE_ERROR, error_code: "service_unavailable" }, status: :service_unavailable
  end

  def authenticate_user!
    render json: { error: "No autorizado", error_code: "unauthorized" }, status: :unauthorized unless resolve_current_user!
  end

  # Resuelve Current.user desde el JWT sin renderizar 401: los gates que deben
  # ocultar recursos con 404 evaluan el flag con la identidad ya cargada.
  def resolve_current_user!
    return @resolved_current_user if defined?(@resolved_current_user)

    Current.user = user_from_token
    @resolved_current_user = Current.user
  end

  def authenticate_admin!
    authenticate_user!
    return if performed?

    unless Current.user.admin?
      render json: { error: "Acceso restringido a administradores", error_code: "forbidden" }, status: :forbidden
    end
  end

  private

  def user_from_token
    token = decoded_token
    user_id = token[:user_id] || token[:player_id]
    user = User.find_by(id: user_id) if user_id
    user if user && valid_token_version?(token, user)
  end

  # Tokens emitidos antes del deploy no traen 'ver': se aceptan mientras la
  # version del usuario siga en 0, y se rechazan tras cualquier incremento
  # (cambio o reseteo de contrasena). Ver enarmapi#258.
  def valid_token_version?(token, user)
    ver = token[:ver]
    return user.token_version.to_i.zero? if ver.nil?

    ver.is_a?(Integer) && ver == user.token_version.to_i
  end

  # Normaliza page/per_page a enteros positivos. Un page mal formado (hash,
  # string, negativo) cae a 1 y per_page se limita a MAX_PER_PAGE, para que un
  # parametro raro no reviente paginate (ver enarmapi#188).
  MAX_PER_PAGE = 100

  def normalized_page
    page = Integer(params[:page])
    page.positive? ? page : 1
  rescue TypeError, ArgumentError
    1
  end

  def normalized_per_page(default: nil)
    value = Integer(params[:per_page])
    value.positive? ? [ value, MAX_PER_PAGE ].min : default
  rescue TypeError, ArgumentError
    default
  end

  # Hash listo para will_paginate; omite per_page si no viene (usa el del modelo).
  def pagination_params(default_per_page: nil)
    per_page = normalized_per_page(default: default_per_page)
    per_page ? { page: normalized_page, per_page: per_page } : { page: normalized_page }
  end

  # Sobre estandar de paginacion para colecciones de will_paginate.
  def paginated_json(collection, key, items)
    {
      current_page: collection.current_page,
      per_page: collection.per_page,
      total_entries: collection.total_entries,
      key => items
    }
  end

  def decoded_token
    header = request.headers["Authorization"]
    header = header.split(" ").last if header
    JsonWebToken.decode(header) || {}
  rescue StandardError
    {}
  end

  def api_blob_url(attachment)
    rails_blob_url(attachment, **ApiUrl.url_options)
  rescue ApiUrl::InvalidOrigin
    Rails.logger.error("#{self.class}##{action_name}: Invalid API_URL configuration")
    nil
  rescue StandardError
    nil
  end
end
