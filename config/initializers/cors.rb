# Be sure to restart your server when you modify this file.

# Avoid CORS issues when API is called from the frontend app.
# Handle Cross-Origin Resource Sharing (CORS) in order to accept cross-origin Ajax requests.

# Read more: https://github.com/cyu/rack-cors

module CorsOrigins
  DEFAULT_ORIGIN = "https://enarm.godieboy.com"
  LOCAL_DEV_ORIGINS = %w[
    http://localhost:5173
    http://127.0.0.1:5173
  ].freeze

  def self.allowed(env = ENV, include_local: Rails.env.development? || Rails.env.test?)
    raw_origins = env["CORS_ORIGINS"].to_s.strip
    raw_origins = env["APP_URL"].to_s.strip if raw_origins.empty?
    raw_origins = DEFAULT_ORIGIN if raw_origins.empty?

    origins = raw_origins.split(",").filter_map do |entry|
      normalized = entry.strip.sub(%r{/+\z}, "")
      next if normalized.empty? || normalized == "*"

      normalized
    end

    origins.concat(LOCAL_DEV_ORIGINS) if include_local
    origins.uniq
  end
end

Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    origins(*CorsOrigins.allowed)

    resource "*",
      headers: :any,
      methods: [ :get, :post, :put, :patch, :delete, :options, :head ]
  end
end
