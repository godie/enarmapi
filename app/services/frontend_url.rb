require "cgi"
require "uri"

# Resuelve y valida el origen configurado del frontend (APP_URL) para construir
# enlaces y redirecciones seguras hacia la app web (recuperación de contraseña,
# Stripe Checkout, etc.).
#
# APP_URL debe ser un origen estricto (scheme://host[:puerto], sin ruta, query,
# fragmento ni credenciales): HTTPS en producción, o HTTP solo hacia loopback
# explícito (localhost, 127.0.0.1, [::1]) en development/test. Si falta o está
# en blanco se usa DEFAULT_ORIGIN; si tiene un valor inválido lanza InvalidOrigin.
class FrontendUrl
  class InvalidOrigin < StandardError; end

  DEFAULT_ORIGIN = "https://enarm.godieboy.com".freeze
  ALLOWED_SCHEMES = %w[http https].freeze
  LOOPBACK_HOSTS = %w[localhost 127.0.0.1 [::1]].freeze
  INVALID_ORIGIN_MESSAGE = "APP_URL inválida: configuración de origen de frontend no válida".freeze

  class << self
    # Resuelve APP_URL de forma estricta: devuelve DEFAULT_ORIGIN si está
    # ausente o en blanco, pero lanza InvalidOrigin si está mal formada o no
    # cumple la política de esquema/host del entorno.
    def origin!(raw_url = ENV["APP_URL"])
      candidate = raw_url.to_s.strip
      return DEFAULT_ORIGIN if candidate.empty?

      uri = parse_origin_uri(candidate)
      raise InvalidOrigin, INVALID_ORIGIN_MESSAGE unless uri

      UrlHostValidator.format_origin(uri)
    end

    # Alias de origin! para mantener una sola política de errores de configuración
    # en todos los flujos (checkout, correos de recuperación y redirecciones).
    def origin(raw_url = ENV["APP_URL"])
      origin!(raw_url)
    end

    def reset_password_url(token, raw_url = ENV["APP_URL"])
      "#{origin!(raw_url)}/reset-password#token=#{CGI.escape(token.to_s)}"
    end

    def parse_origin_uri(value)
      return nil unless value.is_a?(String) && !value.empty? && !value.include?("@")

      uri = parse_http_uri(value)
      return nil unless uri && valid_origin_uri?(uri) && allowed_origin_scheme_and_host?(uri)

      uri
    end

    def parse_http_uri(value)
      return nil unless value.is_a?(String) && !value.empty?

      uri = URI.parse(value)
      return nil unless uri.is_a?(URI::HTTP) && ALLOWED_SCHEMES.include?(uri.scheme)
      return nil unless UrlHostValidator.valid_host?(uri.host) && UrlHostValidator.valid_authority_port?(value, uri)

      uri
    rescue URI::InvalidURIError
      nil
    end

    def same_origin_url?(url, allowed_origin = origin!)
      return false unless url.is_a?(String) && !url.empty? && url == url.strip
      return false if authority_contains_at?(url)

      allowed_uri = parse_origin_uri(allowed_origin)
      parsed_uri = parse_http_uri(url)
      return false unless allowed_uri && parsed_uri && parsed_uri.userinfo.nil?

      same_origin?(parsed_uri, allowed_uri)
    end

    private

    def valid_origin_uri?(uri)
      uri.userinfo.nil? &&
        uri.query.nil? &&
        uri.fragment.nil? &&
        (uri.path.empty? || uri.path.match?(%r{\A/+\z}))
    end

    def allowed_origin_scheme_and_host?(uri)
      return true if uri.scheme == "https"

      uri.scheme == "http" && UrlHostValidator.development_or_test? && loopback_host?(uri.host)
    end

    def loopback_host?(host)
      LOOPBACK_HOSTS.include?(host.to_s.downcase)
    end

    def authority_contains_at?(url)
      UrlHostValidator.extract_authority(url).include?("@")
    end

    def same_origin?(uri, allowed)
      uri.scheme == allowed.scheme &&
        uri.host.casecmp?(allowed.host) &&
        uri.port == allowed.port
    end
  end
end
