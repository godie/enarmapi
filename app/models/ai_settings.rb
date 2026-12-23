# frozen_string_literal: true

# Configuracion singleton de proveedor de IA en BD. La credencial se cifra con
# ActiveSupport::MessageEncryptor usando una clave derivada de secret_key_base
# (sin variables de entorno nuevas). Rotar secret_key_base obliga a reingresarla.
# Precedencia: BD completa -> ENV (#223) -> sin configuracion (503).
class AiSettings < ApplicationRecord
  SINGLETON = 1
  ENCRYPTION_SALT = "ai-settings".freeze
  MAX_FIELD_LENGTH = 255
  MAX_API_KEY_LENGTH = 2048

  validates :provider, inclusion: { in: AiProvider::PROVIDERS }, allow_blank: true
  validates :model, length: { maximum: MAX_FIELD_LENGTH }, allow_blank: true
  validates :base_url, length: { maximum: MAX_FIELD_LENGTH }, allow_blank: true
  validate :valid_base_url_for_save
  validate :valid_api_key_length
  validate :require_api_key_change_on_endpoint_change

  def self.instance
    find_or_initialize_by(singleton: SINGLETON)
  end

  def self.encryptor
    ActiveSupport::MessageEncryptor.new(Rails.application.key_generator.generate_key(ENCRYPTION_SALT, 32))
  end

  # Devuelve nil si no hay clave o si no se puede descifrar (rotacion de secret).
  def api_key
    ciphertext = self[:api_key]
    return nil if ciphertext.blank?

    self.class.encryptor.decrypt_and_verify(ciphertext)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveSupport::MessageVerifier::InvalidSignature
    nil
  end

  def api_key=(value)
    plain = value.to_s.strip
    self[:api_key] = plain.present? ? self.class.encryptor.encrypt_and_sign(plain) : nil
  end

  def api_key_configured?
    self[:api_key].present? && api_key.present?
  end

  def complete?
    return false unless AiProvider::PROVIDERS.include?(provider) && model.present? && api_key_configured?

    candidate = effective_base_url
    return provider == "google" if candidate.nil?

    AiProvider.validated_origin_addresses(candidate).present?
  end

  def self.normalize_base_url(value)
    raw = value.to_s.strip
    return nil if raw.empty?

    uri = URI.parse(raw)
    if uri.scheme.blank? || uri.host.blank? || uri.userinfo.present? || uri.query.present? || uri.fragment.present?
      return raw.sub(%r{/+\z}, "")
    end

    scheme = uri.scheme.downcase
    host = uri.host.downcase
    port = uri.port
    default_port = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
    port_part = default_port || port.nil? ? "" : ":#{port}"
    path = uri.path.to_s.sub(%r{/+\z}, "")
    "#{scheme}://#{host}#{port_part}#{path}"
  rescue URI::InvalidURIError
    raw.sub(%r{/+\z}, "")
  end

  def self.effective_base_url_for(provider, base_url)
    return nil if provider == "google"

    normalize_base_url(base_url.presence || AiProvider.default_base_url_for(provider))
  end

  def effective_base_url
    self.class.effective_base_url_for(provider, base_url)
  end

  # Nunca serializar ni el cifrado ni el audit trail en respuestas accidentales.
  def as_json(options = nil)
    super((options || {}).merge(except: [ :api_key, :last_changed_fields ]))
  end

  def self.effective_config
    row = instance
    if row.persisted? && row.complete?
      return { provider: row.provider, base_url: row.effective_base_url,
               model: row.model, api_key: row.api_key, source: "database" }
    end

    provider = AiProvider.from_env(ENV)
    { provider: provider.name, base_url: provider.base_url,
      model: provider.model, api_key: provider.api_key, source: "environment" }
  rescue AiProvider::NotConfigured
    nil
  end

  def self.source
    effective_config&.dig(:source) || "none"
  end

  # Adapta la configuracion activa al formato que ya consume AiProvider.
  def self.provider_env(config)
    {
      "AI_PROVIDER" => config[:provider],
      "AI_BASE_URL" => config[:base_url],
      "AI_MODEL" => config[:model],
      "AI_API_KEY" => config[:api_key],
      "GOOGLE_API_KEY" => config[:api_key]
    }
  end

  private

  def valid_base_url_for_save
    return if provider.blank? || !AiProvider::PROVIDERS.include?(provider)

    candidate = effective_base_url
    return if candidate.nil?
    return if AiProvider.validated_origin_addresses(candidate).present?

    errors.add(:base_url, "invalida")
  end

  def valid_api_key_length
    return if api_key.to_s.length <= MAX_API_KEY_LENGTH

    errors.add(:api_key, "invalida")
  end

  def require_api_key_change_on_endpoint_change
    return unless persisted? && attribute_in_database(:api_key).present?
    return if will_save_change_to_attribute?(:api_key)

    previous_provider = attribute_in_database(:provider)
    previous_base_url = self.class.effective_base_url_for(previous_provider, attribute_in_database(:base_url))
    return if previous_provider == provider && previous_base_url == effective_base_url

    errors.add(:api_key, "invalida")
  end
end
