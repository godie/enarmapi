# frozen_string_literal: true

# Resuelve y valida el origen configurado de la API (API_URL) para generar
# URLs canonicas de Active Storage sin depender de request.base_url ni de
# encabezados Host / X-Forwarded-Host no confiables.
#
# API_URL debe ser un origen estricto (scheme://host[:puerto], sin ruta, query,
# fragmento ni credenciales): HTTPS en produccion, o HTTP solo hacia loopback
# explicito (localhost, 127.0.0.1, [::1]) en development/test. Si falta o esta
# en blanco se usa DEFAULT_LOCAL_ORIGIN en development/test o DEFAULT_ORIGIN en
# produccion; si tiene un valor invalido lanza InvalidOrigin.
class ApiUrl
  class InvalidOrigin < StandardError; end

  DEFAULT_ORIGIN = "https://enarmapi.godieboy.com".freeze
  DEFAULT_LOCAL_ORIGIN = "http://localhost:3000".freeze
  INVALID_ORIGIN_MESSAGE = "API_URL inválida: configuración de origen de API no válida".freeze

  class << self
    def origin!(raw_url = ENV["API_URL"])
      uri = resolve_uri!(raw_url)
      format_origin(uri)
    end

    def origin(raw_url = ENV["API_URL"])
      origin!(raw_url)
    end

    def url_options(raw_url = ENV["API_URL"])
      uri = resolve_uri!(raw_url)
      {
        protocol: uri.scheme,
        host: uri.host.downcase,
        port: uri.port && uri.port != uri.default_port ? uri.port : nil
      }
    end

    def default_origin
      development_or_test? ? DEFAULT_LOCAL_ORIGIN : DEFAULT_ORIGIN
    end

    private

    def resolve_uri!(raw_url)
      candidate = raw_url.to_s.strip
      candidate = default_origin if candidate.empty?

      uri = FrontendUrl.parse_origin_uri(candidate)
      raise InvalidOrigin, INVALID_ORIGIN_MESSAGE unless uri

      uri
    end

    def development_or_test?
      defined?(Rails) && Rails.respond_to?(:env) && (Rails.env.development? || Rails.env.test?)
    end

    def format_origin(uri)
      port_suffix = uri.port && uri.port != uri.default_port ? ":#{uri.port}" : ""
      "#{uri.scheme}://#{uri.host.downcase}#{port_suffix}"
    end
  end
end
