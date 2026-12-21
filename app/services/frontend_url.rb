require "cgi"
require "uri"

# Resuelve y valida el origen configurado del frontend (APP_URL) para construir
# enlaces y redirecciones seguras hacia la app web (recuperación de contraseña,
# Stripe Checkout, etc.).
#
# APP_URL debe ser un origen http(s) estricto (scheme://host[:puerto], sin
# ruta, query, fragmento ni credenciales). Se eliminan barras finales; si falta
# o está en blanco se usa DEFAULT_ORIGIN.
class FrontendUrl
  class InvalidOrigin < StandardError; end

  DEFAULT_ORIGIN = "https://enarm.godieboy.com".freeze
  ALLOWED_SCHEMES = %w[http https].freeze

  class << self
    # Resuelve APP_URL de forma estricta: devuelve DEFAULT_ORIGIN si está
    # ausente o en blanco, pero lanza InvalidOrigin si está mal formada.
    def origin!(raw_url = ENV["APP_URL"])
      candidate = raw_url.to_s.strip
      return DEFAULT_ORIGIN if candidate.empty?

      uri = parse_origin_uri(candidate)
      unless uri
        raise InvalidOrigin, "APP_URL inválida: debe ser un origen http(s) sin ruta, query, fragmento ni credenciales"
      end

      format_origin(uri)
    end

    # Resuelve APP_URL con fallback seguro a DEFAULT_ORIGIN cuando está ausente,
    # en blanco o mal formada (usado en enlaces de recuperación de contraseña).
    def origin(raw_url = ENV["APP_URL"])
      origin!(raw_url)
    rescue InvalidOrigin
      DEFAULT_ORIGIN
    end

    def reset_password_url(token, raw_url = ENV["APP_URL"])
      "#{origin(raw_url)}/reset-password#token=#{CGI.escape(token.to_s)}"
    end

    def parse_origin_uri(value)
      return nil unless value.is_a?(String) && !value.empty? && !value.include?("@")

      uri = parse_http_uri(value)
      return nil unless uri && valid_origin_uri?(uri)

      uri
    end

    def parse_http_uri(value)
      uri = URI.parse(value.to_s)
      return nil unless uri.is_a?(URI::HTTP) && ALLOWED_SCHEMES.include?(uri.scheme) && !uri.host.to_s.empty?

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

    def format_origin(uri)
      port_suffix = uri.port && uri.port != uri.default_port ? ":#{uri.port}" : ""
      "#{uri.scheme}://#{uri.host}#{port_suffix}"
    end

    def authority_contains_at?(url)
      authority = url.sub(%r{\Ahttps?://}i, "").split(%r{[/?#]}, 2).first
      authority.to_s.include?("@")
    end

    def same_origin?(uri, allowed)
      uri.scheme == allowed.scheme &&
        uri.host.casecmp?(allowed.host) &&
        uri.port == allowed.port
    end
  end
end
