# frozen_string_literal: true

require "posthog"

# Evaluacion server-side de flags con PostHog. Fail-safe OFF: sin credenciales,
# timeout o error devuelve false y nunca bloquea ni rompe un request.
class FeatureFlags
  SPECIALISTS = "specialists".freeze
  STRIPE = "stripe".freeze
  COUPONS = "coupons".freeze
  SUPPORTED_FLAGS = [ SPECIALISTS, STRIPE, COUPONS ].freeze
  CACHE_TTL = 30.seconds
  # Sin secret_key la evaluacion es remota: el SDK acota el request a <= 0.2s
  # sin reintentos. No se usa un Timeout externo porque bajo carga puede
  # dispararse durante la inicializacion del cliente antes del request HTTP.
  REQUEST_TIMEOUT = 0.2

  def self.enabled?(flag, user: nil)
    new.enabled?(flag, user: user)
  end

  # El distinct_id es siempre el id numerico del usuario: nunca email, nombre
  # ni datos personales. Sin usuario autenticado el flag queda OFF.
  def enabled?(flag, user: nil)
    return false unless SUPPORTED_FLAGS.include?(flag)
    return false unless user&.id.is_a?(Integer)

    override = ENV["FEATURE_#{flag.upcase}"]
    if !Rails.env.production? && override.present?
      return ActiveModel::Type::Boolean.new.cast(override.strip) == true
    end
    return false unless configured?

    Rails.cache.fetch("feature_flags:#{flag}:#{user.id}", expires_in: CACHE_TTL) do
      evaluate(flag, user.id.to_s)
    end
  rescue StandardError => e
    Rails.logger.warn("FeatureFlags disabled (#{e.class})")
    false
  end

  def self.client
    @client ||= PostHog::Client.new(
      api_key: ENV["POSTHOG_API_KEY"].to_s.strip,
      host: ENV["POSTHOG_HOST"].to_s.strip,
      feature_flag_request_timeout_seconds: REQUEST_TIMEOUT,
      feature_flag_request_max_retries: 0,
      feature_flags_async_load: true,
      # get_flag emite $feature_flag_called: se descarta en before_send para no
      # generar eventos de captura desde la evaluacion de flags.
      before_send: ->(event) { event[:event] == "$feature_flag_called" ? nil : event },
      on_error: ->(_status, _error) { },
      test_mode: Rails.env.test?
    )
  end

  def self.reset!
    @client = nil
  end

  private

  def configured?
    ENV["POSTHOG_API_KEY"].to_s.strip.present? && ENV["POSTHOG_HOST"].to_s.strip.present?
  end

  def evaluate(flag, distinct_id)
    self.class.client.evaluate_flags(distinct_id, flag_keys: [ flag ]).get_flag(flag) == true
  rescue StandardError => e
    Rails.logger.warn("FeatureFlags evaluation failed (#{e.class})")
    false
  end
end
