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
    "#{uri.scheme}://#{uri.host}#{port_suffix}"
  rescue URI::InvalidURIError
    DEFAULT_ORIGIN
  end

  def self.reset_password_url(token, raw_url = ENV["APP_URL"])
    "#{origin(raw_url)}/reset-password#token=#{CGI.escape(token.to_s)}"
  end

  def self.valid_origin?(uri)
    ALLOWED_SCHEMES.include?(uri.scheme) &&
      !uri.host.to_s.empty? &&
      uri.userinfo.nil? &&
      uri.query.nil? &&
      uri.fragment.nil? &&
      (uri.path.empty? || uri.path == "/")
  end
  private_class_method :valid_origin?
end
