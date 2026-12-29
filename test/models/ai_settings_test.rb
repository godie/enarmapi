# frozen_string_literal: true

require "test_helper"

class AiSettingsTest < ActiveSupport::TestCase
  VALID_URL = "https://openrouter.ai/api/v1".freeze

  setup do
    Resolv.stubs(:getaddresses).returns([ "93.184.216.34" ])
  end

  teardown do
    AiSettings.delete_all
  end

  test "api_key is stripped, stored encrypted, and decrypts back" do
    settings = AiSettings.instance
    settings.assign_attributes(
      provider: "openai_compatible",
      base_url: VALID_URL,
      model: "synthetic/model",
      api_key: "  secret-api-key-123  "
    )
    settings.save!

    raw_ciphertext = settings.read_attribute(:api_key)
    assert_not_nil raw_ciphertext
    assert_not_includes raw_ciphertext, "secret-api-key-123"
    assert_includes raw_ciphertext, "--"
    assert_equal "secret-api-key-123", settings.reload.api_key
    assert settings.api_key_configured?
  end

  test "decrypts pre-refactor ciphertext produced directly by MessageEncryptor" do
    legacy_key = Rails.application.key_generator.generate_key(AiSettings::ENCRYPTION_SALT, 32)
    legacy_ciphertext = ActiveSupport::MessageEncryptor.new(legacy_key).encrypt_and_sign("legacy-secret-key")

    settings = AiSettings.instance
    settings.assign_attributes(provider: "google", model: "gemini-2.0-flash")
    settings[:api_key] = legacy_ciphertext
    settings.save!

    assert_equal "legacy-secret-key", settings.reload.api_key
    assert settings.api_key_configured?
  end

  test "blank api_key assignment stores nil" do
    settings = AiSettings.instance
    settings.assign_attributes(provider: "google", model: "gemini-2.0-flash", api_key: "initial-key")
    settings.save!

    [ nil, "", "   " ].each do |blank_value|
      settings.api_key = blank_value
      assert_nil settings[:api_key]
      assert_nil settings.api_key
      assert_not settings.api_key_configured?
    end
  end

  test "invalid or wrong-key ciphertext rescues InvalidMessage and returns nil" do
    settings = AiSettings.instance
    settings.assign_attributes(provider: "google", model: "gemini-2.0-flash")
    settings[:api_key] = "corrupted-ciphertext"
    settings.save!

    assert_nil settings.reload.api_key
    assert_not settings.api_key_configured?

    wrong_key = Rails.application.key_generator.generate_key("different-salt", 32)
    wrong_ciphertext = ActiveSupport::MessageEncryptor.new(wrong_key).encrypt_and_sign("other-secret")
    settings.update_column(:api_key, wrong_ciphertext)

    assert_nil settings.reload.api_key
    assert_not settings.api_key_configured?
  end

  test "invalid signature rescues InvalidSignature and returns nil" do
    settings = AiSettings.instance
    settings.assign_attributes(provider: "google", model: "gemini-2.0-flash", api_key: "valid-key")
    settings.save!

    failing_encryptor = Object.new
    failing_encryptor.define_singleton_method(:decrypt_and_verify) do |_ciphertext|
      raise ActiveSupport::MessageVerifier::InvalidSignature
    end

    EncryptableAttribute.stub(:encryptor_for, failing_encryptor) do
      assert_nil settings.api_key
      assert_not settings.api_key_configured?
    end
  end

  test "as_json redacts api_key and last_changed_fields" do
    settings = AiSettings.instance
    settings.assign_attributes(
      provider: "openai_compatible",
      base_url: VALID_URL,
      model: "synthetic/model",
      api_key: "super-secret-token",
      last_changed_fields: '["api_key"]'
    )
    settings.save!

    json = settings.as_json
    assert_not_includes json.keys, "api_key"
    assert_not_includes json.keys, "last_changed_fields"
    assert_not_includes json.to_s, "super-secret-token"
    assert_not_includes json.to_s, settings[:api_key]
  end

  test "preserves dirty tracking on api_key for endpoint change validation" do
    settings = AiSettings.instance
    settings.assign_attributes(
      provider: "openai_compatible",
      base_url: VALID_URL,
      model: "synthetic/model",
      api_key: "initial-key"
    )
    settings.save!

    settings = AiSettings.instance
    assert_not settings.update(base_url: "https://other.example/api/v1")
    assert_includes settings.errors[:api_key], "invalida"

    settings = AiSettings.instance
    assert settings.update(base_url: "https://other.example/api/v1", api_key: "rotated-key")
    assert_equal "rotated-key", settings.reload.api_key
  end
end
