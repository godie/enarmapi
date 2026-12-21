require "cgi"
require "ipaddr"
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
  IPV4_REGEX = /\A(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\z/
  HOSTNAME_LABEL_REGEX = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/i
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

      format_origin(uri)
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
      return nil unless valid_host?(uri.host) && valid_authority_port?(value, uri)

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

      uri.scheme == "http" && allow_loopback_http? && loopback_host?(uri.host)
    end

    def allow_loopback_http?
      defined?(Rails) && Rails.respond_to?(:env) && (Rails.env.development? || Rails.env.test?)
    end

    def loopback_host?(host)
      LOOPBACK_HOSTS.include?(host.to_s.downcase)
    end

    def valid_host?(host)
      return false unless host.is_a?(String) && !host.empty?
      return true if IPV4_REGEX.match?(host)
      return valid_ipv6_literal?(host) if host.start_with?("[") || host.end_with?("]")
      return false if host.length > 253

      labels = host.split(".", -1)
      return false if labels.empty? || labels.any? { |label| !HOSTNAME_LABEL_REGEX.match?(label) }

      !labels.last.match?(/\A\d+\z/)
    end

    def valid_ipv6_literal?(host)
      return false unless host.start_with?("[") && host.end_with?("]") && !host.include?("%")

      IPAddr.new(host[1..-2]).ipv6?
    rescue IPAddr::InvalidAddress
      false
    end

    def valid_authority_port?(url, uri)
      return false unless uri.port.is_a?(Integer) && uri.port.between?(1, 65535)

      port_part = extract_port_part(extract_authority(url))
      return true if port_part.nil?

      port_part.match?(/\A[1-9]\d*\z/)
    end

    def extract_authority(url)
      url.sub(%r{\Ahttps?://}i, "").split(%r{[/?#]}, 2).first.to_s
    end

    def extract_port_part(authority)
      if authority.start_with?("[")
        match = authority.match(/\A\[[^\]]+\](?::(.*))?\z/)
        return "" unless match

        match[1]
      elsif authority.include?(":")
        authority.split(":", 2).last
      end
    end

    def format_origin(uri)
      port_suffix = uri.port && uri.port != uri.default_port ? ":#{uri.port}" : ""
      "#{uri.scheme}://#{uri.host.downcase}#{port_suffix}"
    end

    def authority_contains_at?(url)
      extract_authority(url).include?("@")
    end

    def same_origin?(uri, allowed)
      uri.scheme == allowed.scheme &&
        uri.host.casecmp?(allowed.host) &&
        uri.port == allowed.port
    end
  end
end
