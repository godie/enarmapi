# frozen_string_literal: true

require "net/http"
require "json"
require "base64"
require "uri"

# Unico punto de seleccion y llamada de proveedores de IA por configuracion.
# - google (default): conserva la integracion Gemini actual y GOOGLE_API_KEY.
# - openai_compatible: API /chat/completions (OpenAI, OpenRouter, etc.).
# - anthropic_compatible: API /v1/messages (Claude y compatibles).
#
# Configuracion solo por ENV; nunca se registran claves ni prompts con datos de
# usuario. Los provesores gratuitos son lentos o intermitentes: timeouts y
# reintentos acotados. Ver enarmapi#223.
class AiProvider
  class NotConfigured < StandardError; end
  class ProviderError < StandardError; end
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
  READ_TIMEOUT = 60
  MAX_RETRIES = 2 # 1 intento inicial + hasta 2 reintentos
  RETRYABLE_STATUS = [ 429, 500, 502, 503, 504 ].freeze
  NOT_CONFIGURED_MESSAGE = "La generacion con IA todavia no esta disponible".freeze
  ERROR_MESSAGE = "El proveedor de IA no respondio correctamente".freeze
  INVALID_RESPONSE_MESSAGE = "La respuesta del proveedor no es valida".freeze

  attr_reader :name, :api_key, :base_url, :model, :env

  def self.configured?(env = ENV)
    new(env).configured?
  rescue NotConfigured
    false
  end

  def self.from_env(env = ENV)
    new(env)
  end

  def initialize(env = ENV)
    @env = env
    @name = (env["AI_PROVIDER"].to_s.strip.downcase.presence || DEFAULT_PROVIDER)
    raise NotConfigured, NOT_CONFIGURED_MESSAGE unless PROVIDERS.include?(@name)

    @api_key = credential(env)
    raise NotConfigured, NOT_CONFIGURED_MESSAGE if @api_key.blank?

    @model = env["AI_MODEL"].to_s.strip.presence || DEFAULT_MODEL[@name]
    @base_url = base_url_for(env)
  end

  def configured?
    api_key.present?
  end

  # 文本 plano o JSON; pdf_bytes solo se adjunta cuando el proveedor lo soporta.
  def generate_text(prompt, pdf_bytes: nil)
    raise NotConfigured, NOT_CONFIGURED_MESSAGE unless configured?

    case name
    when "google"
      google_text(prompt, pdf_bytes)
    when "openai_compatible"
      openai_text(prompt, pdf_bytes)
    when "anthropic_compatible"
      anthropic_text(prompt, pdf_bytes)
    end
  end

  # Extrae JSON estricto de una respuesta (con o sin bloque de codigo markdown).
  # Nunca regresa contenido crudo al llamador si no es JSON valido.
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

  def base_url_for(env)
    raw = env["AI_BASE_URL"].to_s.strip
    return raw if raw.present? && http_url?(raw)

    return DEFAULT_OPENAI_BASE_URL if name == "openai_compatible"
    return DEFAULT_ANTHROPIC_BASE_URL if name == "anthropic_compatible"

    nil
  end

  def http_url?(value)
    uri = URI.parse(value)
    (uri.scheme == "https" || uri.scheme == "http") && uri.host.present? && uri.userinfo.nil?
  rescue URI::InvalidURIError
    false
  end

  # Google conserva la gema y el contrato de client.generate_content.
  def google_text(prompt, pdf_bytes)
    parts = pdf_bytes ? [ { text: prompt },
                          { inline_data: { mime_type: "application/pdf",
                                           data: Base64.strict_encode64(pdf_bytes) } } ]
                      : { text: prompt }
    with_retries do
      client = GenerativeAiService.client(model: model)
      response = client.generate_content({ contents: { role: "user", parts: parts } })
      response.content.to_s
    end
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
    raise ProviderError, ERROR_MESSAGE unless http_url?(url)

    with_retries do
      request = Net::HTTP::Post.new(uri.request_uri)
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/json"
      extra_headers.each { |key, value| request[key] = value }
      request.body = JSON.generate(body)

      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = OPEN_TIMEOUT
      http.read_timeout = READ_TIMEOUT
      response = http.request(request)
      raise ProviderError, ERROR_MESSAGE if RETRYABLE_STATUS.include?(response.code.to_i)

      unless response.code.to_i.between?(200, 299)
        raise ProviderError, ERROR_MESSAGE
      end

      yield JSON.parse(response.body)
    end
  rescue JSON::ParserError, SocketError, IOError, Timeout::Error, SystemCallError, OpenSSL::SSL::SSLError
    raise ProviderError, ERROR_MESSAGE
  end

  def with_retries
    attempts = 0
    begin
      attempts += 1
      yield
    rescue ProviderError, Timeout::Error
      raise if attempts > MAX_RETRIES

      sleep(retry_delay) unless ENV["RAILS_ENV"] == "test"
      retry
    end
  end

  def retry_delay
    0.5 * attempts
  end
end
