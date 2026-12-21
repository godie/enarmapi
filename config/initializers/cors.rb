# Be sure to restart your server when you modify this file.

# Avoid CORS issues when API is called from the frontend app.
# Handle Cross-Origin Resource Sharing (CORS) in order to accept cross-origin Ajax requests.

# Read more: https://github.com/cyu/rack-cors

module CorsOrigins
  LOCAL_DEV_ORIGINS = %w[
    http://localhost:5173
    http://127.0.0.1:5173
  ].freeze

  class << self
    def allowed(env = ENV, include_local: Rails.env.development? || Rails.env.test?)
      raw_origins = env["CORS_ORIGINS"].to_s.strip
      raw_origins = env["APP_URL"].to_s.strip if raw_origins.empty?
      raw_origins = FrontendUrl::DEFAULT_ORIGIN if raw_origins.empty?

      origins = raw_origins.split(",").filter_map do |entry|
        normalize_origin(entry)
      end

      origins.concat(LOCAL_DEV_ORIGINS) if include_local
      origins.uniq
    end

    private

    def normalize_origin(entry)
      candidate = entry.to_s.strip
      return nil if candidate.empty?

      FrontendUrl.origin!(candidate)
    rescue FrontendUrl::InvalidOrigin
      nil
    end
  end
end

Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    origins do |source, _env|
      CorsOrigins.allowed.include?(source)
    end

    resource "*",
      headers: :any,
      methods: [ :get, :post, :put, :patch, :delete, :options, :head ]
  end
end
