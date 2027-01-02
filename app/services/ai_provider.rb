# frozen_string_literal: true

require "net/http"
require "json"
require "base64"
require "ipaddr"
require "resolv"
require "uri"
require "gemini-ai"

# Unico punto de seleccion y llamada de proveedores de IA por configuracion.
# - google (default): conserva la integracion Gemini actual y GOOGLE_API_KEY.
# - openai_compatible: API /chat/completions (OpenAI, OpenRouter, etc.).
# - anthropic_compatible: API /v1/messages (Claude y compatibles).
#
# Configuracion activa desde AiSettings (BD) con fallback a ENV; nunca se
# registran claves ni prompts con datos de usuario. Los proveedores gratuitos
# son lentos o intermitentes: timeouts y reintentos acotados. AI_BASE_URL se
# valida contra SSRF antes de conectar y al guardar en BD. Ver enarmapi#223.
class AiProvider
  class NotConfigured < StandardError; end
  class ProviderError < StandardError; end
  class TransientProviderError < ProviderError; end
  class InvalidResponse < StandardError; end

  PROVIDERS = %w[google openai_compatible anthropic_compatible].freeze
  DEFAULT_PROVIDER = "google"
  DEFAULT_OPENAI_BASE_URL = "https://openrouter.ai/api/v1".freeze
  DEFAULT_ANTHROPIC_BASE_URL = "https://api.anthropic.com".freeze
  DEFAULT_MODEL = {
    "google" => "gemini-1.5-flash",
    "openai_compatible" => "openai/gpt-4o-mini",
    "anthropic_compatible" => "claude-3-5-haiku-latest"
  }.freeze

  OPEN_TIMEOUT = 8
  READ_TIMEOUT = 30
  MAX_RETRIES = 2 # 1 intento inicial + hasta 2 reintentos
  TOTAL_TIMEOUT = 60 # Presupuesto maximo total entre intentos y esperas
  MAX_RESPONSE_BYTES = 1.megabyte
  RETRYABLE_STATUS = [ 429, 500, 502, 503, 504 ].freeze
  NOT_CONFIGURED_MESSAGE = "La generacion con IA todavia no esta disponible".freeze
  ERROR_MESSAGE = "El proveedor de IA no respondio correctamente".freeze
  INVALID_RESPONSE_MESSAGE = "La respuesta del proveedor no es valida".freeze
  DEFAULT_SLEEPER = ->(seconds) { Kernel.sleep(seconds) }
  DEFAULT_CLOCK = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
  BLOCKED_NETWORKS = %w[
    0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16
    172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4
    ::/128 ::1/128 fc00::/7 fe80::/10 ff00::/8 2001:db8::/32
    ::ffff:0:0/96 64:ff9b::/96 2002::/16
  ].map { |cidr| IPAddr.new(cidr) }.freeze

  attr_reader :name, :api_key, :base_url, :model, :open_timeout, :read_timeout, :max_retries, :total_timeout

  def self.configured?(env = ENV)
    return AiSettings.effective_config.present? if env.equal?(ENV)

    new(env).configured?
  rescue NotConfigured
    false
  end

  def self.from_env(env = ENV, sleeper: DEFAULT_SLEEPER, **options)
    new(env, sleeper: sleeper, **options)
  end

  # Proveedor activo segun configuracion en BD (preferida) o ENV (fallback).
  def self.from_active(sleeper: DEFAULT_SLEEPER, **options)
    config = AiSettings.effective_config
    raise NotConfigured, NOT_CONFIGURED_MESSAGE unless config

    new(AiSettings.provider_env(config), sleeper: sleeper, **options)
  end

  def self.default_base_url_for(name)
    return DEFAULT_OPENAI_BASE_URL if name == "openai_compatible"
    return DEFAULT_ANTHROPIC_BASE_URL if name == "anthropic_compatible"

    nil
  end

  def initialize(env = ENV, sleeper: DEFAULT_SLEEPER, open_timeout: OPEN_TIMEOUT,
                 read_timeout: READ_TIMEOUT, max_retries: MAX_RETRIES,
                 total_timeout: TOTAL_TIMEOUT, clock: DEFAULT_CLOCK)
    @env = env
    @sleeper = sleeper
    @clock = clock
    @open_timeout = open_timeout
    @read_timeout = read_timeout
    @max_retries = max_retries
    @total_timeout = total_timeout
    @name = env["AI_PROVIDER"].to_s.strip.downcase.presence || DEFAULT_PROVIDER
    raise NotConfigured, NOT_CONFIGURED_MESSAGE unless PROVIDERS.include?(@name)

    @api_key = credential(env)
    raise NotConfigured, NOT_CONFIGURED_MESSAGE if @api_key.blank?

    @base_url = resolve_base_url(env)
    @model = env["AI_MODEL"].to_s.strip.presence || DEFAULT_MODEL[@name]
  end

  def configured?
    api_key.present?
  end

  def generate_text(prompt, pdf_bytes: nil)
    raise NotConfigured, NOT_CONFIGURED_MESSAGE unless configured?

    case name
    when "google" then google_text(prompt, pdf_bytes)
    when "openai_compatible" then openai_text(prompt, pdf_bytes)
    when "anthropic_compatible" then anthropic_text(prompt, pdf_bytes)
    end
  end

  # Extrae JSON estricto de una respuesta (con o sin bloque de codigo markdown).
  def self.parse_json(text)
    cleaned = text.to_s.gsub(/```(?:json)?\s*/i, "").gsub(/```/, "").strip
    raise InvalidResponse, INVALID_RESPONSE_MESSAGE if cleaned.empty?

    JSON.parse(cleaned)
  rescue JSON::ParserError
    raise InvalidResponse, INVALID_RESPONSE_MESSAGE
  end

  private

  def credential(env)
    return env["GOOGLE_API_KEY"].to_s.strip if name == "google"

    env["AI_API_KEY"].to_s.strip
  end

  # Una URL explicita invalida NO cae silenciosamente al host por defecto:
  # falla con NotConfigured (503 neutral).
  def resolve_base_url(env)
    raw = env["AI_BASE_URL"].to_s.strip
    # Google usa el SDK Gemini y no tiene URL base REST propia.
    return nil if raw.empty? && default_base_url.nil?

    candidate = raw.empty? ? default_base_url : raw
    raise NotConfigured, NOT_CONFIGURED_MESSAGE if candidate.blank?

    # Se resuelve y valida una sola vez (tambien para el default) y se guarda
    # para anclar la conexion: nunca se vuelve a consultar DNS antes de conectar.
    @validated_addresses = self.class.validated_origin_addresses(candidate)
    raise NotConfigured, NOT_CONFIGURED_MESSAGE if @validated_addresses.empty?

    candidate
  end

  def default_base_url
    self.class.default_base_url_for(name)
  end

  def self.validated_origin_addresses(value)
    uri = URI.parse(value.to_s)
    return [] unless uri.is_a?(URI::HTTPS) || (uri.scheme == "http" && !production?)
    return [] unless uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?
    return [] unless uri.port.between?(1, 65535)
    return [] unless uri.path.empty? || uri.path == "/" || uri.path.start_with?("/")

    validated_addresses(uri.host)
  rescue URI::InvalidURIError
    []
  end

  def self.production?
    defined?(Rails) && Rails.respond_to?(:env) && Rails.env.production?
  end

  # Bloquea literales privados/loopback/link-local/no especificados (IPv4 e
  # IPv6) y cualquier hostname que resuelva a direcciones no publicas.
  # Devuelve la lista de IPs publicas validadas para anclar la conexion.
  def self.validated_addresses(host)
    return [] if host.blank? || host.casecmp?("localhost") ||
                 host.downcase.end_with?(".localhost", ".local", ".internal")

    addresses = if ip_literal?(host)
                  [ host.delete_prefix("[").delete_suffix("]") ]
    else
                  Resolv.getaddresses(host)
    end
    return [] if addresses.empty?

    ips = addresses.map { |address| IPAddr.new(address) }
    return [] unless ips.all? { |ip| public_ip?(ip) }

    ips.map { |ip| ip.native.to_s }
  rescue IPAddr::InvalidAddressError, Resolv::ResolvError
    []
  end

  def self.ip_literal?(host)
    IPAddr.new(host.delete_prefix("[").delete_suffix("]"))
    true
  rescue IPAddr::InvalidAddressError
    false
  end

  def self.public_ip?(ip)
    # IPv4-mapped IPv6 (::ffff:127.0.0.1, etc.) reporta ipv4?/loopback?/private?
    # false en Ruby IPAddr: se normaliza a IPv4 antes de evaluar.
    ip = ip.native
    return false if ip.loopback? || ip.private? || ip.link_local?

    BLOCKED_NETWORKS.none? { |net| net.ipv4? == ip.ipv4? && net.include?(ip) }
  end

  # Construye el cliente Gemini para el proveedor google (migra la
  # responsabilidad de GenerativeAiService.client).
  def self.client(model: "gemini-1.5-flash", api_key: ENV["GOOGLE_API_KEY"],
                  open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT)
    raise NotConfigured, NOT_CONFIGURED_MESSAGE unless api_key.present?

    Gemini.new(
      credentials: {
        service: "generative-language-api",
        api_key: api_key
      },
      options: {
        model: model,
        server_sent_events: true,
        connection: {
          request: {
            open_timeout: open_timeout,
            read_timeout: read_timeout,
            timeout: read_timeout
          }
        }
      }
    )
  end

  # Google conserva la gema y el contrato de client.generate_content.
  def google_text(prompt, pdf_bytes)
    parts = pdf_bytes ? [ { text: prompt },
                          { inline_data: { mime_type: "application/pdf",
                                           data: Base64.strict_encode64(pdf_bytes) } } ]
                      : { text: prompt }
    with_retries do |remaining|
      client = AiProvider.client(
        model: model,
        api_key: api_key,
        open_timeout: [ @open_timeout, remaining ].min,
        read_timeout: [ @read_timeout, remaining ].min
      )
      response = within_deadline(remaining) do
        client.generate_content({ contents: { role: "user", parts: parts } })
      end
      text = response.content.to_s
      # El SDK de Gemini no expone streaming de respuesta: se acota antes de
      # devolverla al parseo para no materializar salidas desmedidas.
      raise ProviderError, ERROR_MESSAGE if text.bytesize > MAX_RESPONSE_BYTES

      text
    end
  rescue Faraday::TimeoutError, Faraday::ConnectionFailed, Timeout::Error
    raise TransientProviderError, ERROR_MESSAGE
  end

  def openai_text(prompt, pdf_bytes)
    content = if pdf_bytes
                data_url = "data:application/pdf;base64,#{Base64.strict_encode64(pdf_bytes)}"
                [ { type: "text", text: prompt },
                  { type: "file", file: { filename: "documento.pdf", file_data: data_url } } ]
    else
                prompt
    end
    body = {
      model: model,
      messages: [ { role: "user", content: content } ],
      response_format: { type: "json_object" }
    }
    post_json("#{base_url.chomp('/')}/chat/completions", body,
              "Authorization" => "Bearer #{api_key}") do |parsed|
      parsed.dig("choices", 0, "message", "content").to_s
    end
  end

  def anthropic_text(prompt, pdf_bytes)
    blocks = []
    if pdf_bytes
      blocks << { type: "document", source: { type: "base64",
                                              media_type: "application/pdf",
                                              data: Base64.strict_encode64(pdf_bytes) } }
    end
    blocks << { type: "text", text: prompt }
    body = {
      model: model,
      max_tokens: 4096,
      messages: [ { role: "user", content: blocks } ]
    }
    post_json("#{base_url.chomp('/')}/v1/messages", body,
              "x-api-key" => api_key, "anthropic-version" => "2023-06-01") do |parsed|
      parsed["content"].to_a.select { |b| b["type"] == "text" }.map { |b| b["text"].to_s }.join
    end
  end

  def post_json(url, body, extra_headers)
    uri = URI.parse(url)
    raise ProviderError, ERROR_MESSAGE if @validated_addresses.blank?

    # Se ancla la conexion a una IP ya validada para cerrar el intervalo de
    # DNS rebinding: Net::HTTP conserva uri.host para SNI, verificacion de
    # certificado y cabecera Host, pero conecta solo a esta IP.
    pinned_ips = @validated_addresses

    with_retries do |remaining|
      request = Net::HTTP::Post.new(uri.request_uri)
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/json"
      extra_headers.each { |key, value| request[key] = value }
      request.body = JSON.generate(body)

      http = Net::HTTP.new(uri.host, uri.port)
      http.ipaddr = pinned_ips.first
      http.use_ssl = uri.scheme == "https"
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER if http.use_ssl?
      # Net::HTTP no sigue redirects por defecto.
      http.open_timeout = [ @open_timeout, remaining ].min
      http.read_timeout = [ @read_timeout, remaining ].min
      payload = within_deadline(remaining) { read_limited_response(http, request) }
      yield JSON.parse(payload)
    end
  rescue JSON::ParserError, SocketError, IOError, Timeout::Error, SystemCallError,
         OpenSSL::SSL::SSLError, EOFError
    raise TransientProviderError, ERROR_MESSAGE
  end

  # Lee como maximo MAX_RESPONSE_BYTES antes de parsear: nunca materializa una
  # respuesta desmedida ni expone su contenido en logs/errores.
  def read_limited_response(http, request)
    payload = +""
    http.request(request) do |response|
      code = response.code.to_i
      if code.between?(200, 299) && response["content-length"].to_i > MAX_RESPONSE_BYTES
        raise ProviderError, ERROR_MESSAGE
      end
      raise error_for_status(code), ERROR_MESSAGE unless code.between?(200, 299)

      response.read_body do |chunk|
        payload << chunk
        raise ProviderError, ERROR_MESSAGE if payload.bytesize > MAX_RESPONSE_BYTES
      end
    end
    payload
  end

  def error_for_status(code)
    RETRYABLE_STATUS.include?(code) ? TransientProviderError : ProviderError
  end

  # Presupuesto de pared para una solicitud completa: read_timeout aplica por
  # lectura, no al total de la respuesta (incluidos chunks lentos).
  def within_deadline(seconds)
    Timeout.timeout([ seconds.to_f, 0.001 ].max) { yield }
  end

  # Solo reintenta errores transitorios dentro del presupuesto total de tiempo.
  def with_retries
    attempts = 0
    deadline = @clock.call + @total_timeout
    begin
      remaining = deadline - @clock.call
      raise TransientProviderError, ERROR_MESSAGE if remaining <= 0

      attempts += 1
      yield remaining
    rescue TransientProviderError
      raise if attempts > @max_retries

      delay = 0.5 * attempts
      remaining_after = deadline - @clock.call
      raise if remaining_after <= delay

      @sleeper.call(delay)
      retry
    end
  end
end
