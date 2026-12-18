require "cgi"
require "uri"

# Resuelve y valida el origen configurado del frontend (APP_URL) para construir
# enlaces y redirecciones seguras hacia la app web.
class FrontendUrl
  DEFAULT_ORIGIN = "https://enarm.godieboy.com"
  ALLOWED_SCHEMES = %w[http https].freeze

  def self.origin(raw_url = ENV["APP_URL"])
    candidate = raw_url.to_s.strip
    return DEFAULT_ORIGIN if candidate.empty?

    uri = URI.parse(candidate)
    return DEFAULT_ORIGIN unless valid_origin?(uri)

    port_suffix = uri.port && uri.port != uri.default_port ? ":#{uri.port}" : ""
    normalized_origin = "#{uri.scheme}://#{uri.host.downcase}#{port_suffix}"
    return DEFAULT_ORIGIN if production? && normalized_origin != DEFAULT_ORIGIN

    normalized_origin
  rescue URI::InvalidURIError
    DEFAULT_ORIGIN
  end

  def self.reset_password_url(token, raw_url = ENV["APP_URL"])
    "#{origin(raw_url)}/reset-password#token=#{CGI.escape(token.to_s)}"
  end

  def self.valid_origin?(uri)
    allowed_schemes = production? ? [ "https" ] : ALLOWED_SCHEMES

    allowed_schemes.include?(uri.scheme) &&
      !uri.host.to_s.empty? &&
      uri.userinfo.nil? &&
      uri.query.nil? &&
      uri.fragment.nil? &&
      (uri.path.empty? || uri.path == "/")
  end
  private_class_method :valid_origin?

  def self.production?
    defined?(Rails) && Rails.env.production?
  end
  private_class_method :production?
end
