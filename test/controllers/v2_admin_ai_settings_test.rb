require "test_helper"

# Configuracion de IA en BD: cifrado en reposo, precedencia BD > ENV > none,
# validacion SSRF al guardar, permisos de admin y endpoint de prueba neutral.
class V2AdminAiSettingsTest < ActionDispatch::IntegrationTest
  AI_ENV_KEYS = %w[AI_PROVIDER AI_BASE_URL AI_API_KEY AI_MODEL GOOGLE_API_KEY].freeze
  SYNTHETIC_KEY = "synthetic-db-provider-key".freeze
  SYNTHETIC_ENV_KEY = "synthetic-env-provider-key".freeze
  VALID_URL = "https://openrouter.ai/api/v1".freeze

  setup do
    @saved_env = AI_ENV_KEYS.to_h { |key| [ key, ENV[key] ] }
    AI_ENV_KEYS.each { |key| ENV.delete(key) }
    Resolv.stubs(:getaddresses).returns([ "93.184.216.34" ])

    @admin = User.create!(email: "ai-admin@example.com", password: "password123", username: "aiadmin", role: :admin)
    @player = User.create!(email: "ai-player@example.com", password: "password123", username: "aiplayer")
    @admin_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: @admin.id)}" }
    @player_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: @player.id)}" }
  end

  teardown do
    AI_ENV_KEYS.each { |key| ENV[key] = @saved_env[key] }
    AiSettings.delete_all
  end

  def save_settings(attrs = {})
    put "/v2/admin/ai_settings",
        params: { provider: "openai_compatible", base_url: VALID_URL,
                  model: "synthetic/free-model", api_key: SYNTHETIC_KEY }.merge(attrs),
        headers: @admin_headers, as: :json
  end

  def assert_no_secret_leak(body)
    refute_includes body, SYNTHETIC_KEY
    refute_includes body, SYNTHETIC_ENV_KEY
    refute_includes body, "sk-or-"
  end

  test "API key is encrypted at rest and never returned in responses" do
    save_settings
    assert_response :success

    stored = AiSettings.connection.select_value("SELECT api_key FROM ai_settings LIMIT 1")
    assert_not_equal SYNTHETIC_KEY, stored
    assert_includes stored, "--"
    assert_equal SYNTHETIC_KEY, AiSettings.instance.api_key
    assert_no_secret_leak response.body

    get "/v2/admin/ai_settings", headers: @admin_headers
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal "database", json["source"]
    assert_equal true, json["api_key_configured"]
    assert_equal "openai_compatible", json["provider"]
    assert_equal VALID_URL, json["base_url"]
    assert_equal "synthetic/free-model", json["model"]
    assert_equal({ "id" => @admin.id, "username" => "aiadmin" }, json["updated_by"])
    assert_not_nil json["updated_at"]
    assert_not_includes json.keys, "api_key"
    assert_no_secret_leak response.body
  end

  test "as_json never exposes the encrypted credential or audit field names" do
    settings = AiSettings.instance
    settings.assign_attributes(singleton: 1, provider: "openai_compatible", base_url: VALID_URL,
                               model: "synthetic/free-model", api_key: SYNTHETIC_KEY, updated_by_id: @admin.id)
    settings.save!

    dumped = settings.as_json.to_s
    assert_no_secret_leak dumped
    assert_not_includes dumped, "last_changed_fields"
  end

  test "DB overrides ENV and ENV is used as fallback when DB is absent or incomplete" do
    ENV["AI_PROVIDER"] = "openai_compatible"
    ENV["AI_BASE_URL"] = "https://api.openrouter.example/v1"
    ENV["AI_API_KEY"] = SYNTHETIC_ENV_KEY
    ENV["AI_MODEL"] = "synthetic/env-model"

    get "/v2/admin/ai_settings", headers: @admin_headers
    assert_equal "environment", JSON.parse(response.body)["source"]
    assert_equal SYNTHETIC_ENV_KEY, AiSettings.effective_config[:api_key]
    assert_equal GenerativeAiService.configured?, true

    save_settings(model: "synthetic/db-model")
    assert_equal "database", JSON.parse(response.body)["source"]
    assert_equal SYNTHETIC_KEY, AiSettings.effective_config[:api_key]
    assert_equal "synthetic/db-model", AiSettings.effective_config[:model]

    # Sin clave en BD, se cae al fallback de ENV.
    put "/v2/admin/ai_settings", params: { clear_api_key: true }, headers: @admin_headers, as: :json
    assert_response :success
    assert_equal "environment", JSON.parse(response.body)["source"]
    assert_equal SYNTHETIC_ENV_KEY, AiSettings.effective_config[:api_key]
  end

  test "with neither DB nor ENV the source is none and generation is not configured" do
    get "/v2/admin/ai_settings", headers: @admin_headers
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal "none", json["source"]
    assert_equal false, json["api_key_configured"]
    assert_not GenerativeAiService.configured?

    post "/v2/admin/ai_settings/test", headers: @admin_headers, as: :json
    assert_response :service_unavailable
    assert_equal false, JSON.parse(response.body)["ok"]
    assert_equal AiProvider::NOT_CONFIGURED_MESSAGE, JSON.parse(response.body)["message"]
  end

  test "SSRF base_url is rejected at save time with a neutral 422" do
    [ "https://127.0.0.1/v1", "https://169.254.169.254/latest",
      "https://[::ffff:127.0.0.1]/v1", "https://localhost/v1", "https://user:pass@openrouter.ai/v1",
      "not-a-url" ].each do |bad_url|
      save_settings(base_url: bad_url)
      assert_response :unprocessable_content, "debe rechazar #{bad_url}"
      assert_no_secret_leak response.body
      refute_includes response.body, bad_url
      assert_not AiSettings.instance.persisted?
    end

    Rails.env.stub(:production?, true) do
      save_settings(base_url: "http://openrouter.ai/api/v1")
      assert_response :unprocessable_content
    end
  end

  test "invalid provider and first-save without api_key are rejected with 422" do
    save_settings(provider: "unknown")
    assert_response :unprocessable_content

    put "/v2/admin/ai_settings",
        params: { provider: "openai_compatible", base_url: VALID_URL, model: "synthetic/free-model" },
        headers: @admin_headers, as: :json
    assert_response :unprocessable_content
    assert_not AiSettings.instance.persisted?
  end

  test "partial update preserves the stored key and clear_api_key removes it" do
    save_settings
    assert_response :success

    put "/v2/admin/ai_settings", params: { model: "synthetic/other-model" },
        headers: @admin_headers, as: :json
    assert_response :success
    assert_equal SYNTHETIC_KEY, AiSettings.instance.api_key
    assert_equal "synthetic/other-model", AiSettings.instance.model
    assert_equal "database", JSON.parse(response.body)["source"]

    put "/v2/admin/ai_settings", params: { api_key: "", clear_api_key: true },
        headers: @admin_headers, as: :json
    assert_response :success
    assert_nil AiSettings.instance.api_key
    assert_equal false, JSON.parse(response.body)["api_key_configured"]
    assert_equal "none", JSON.parse(response.body)["source"]
  end

  test "changing base_url or provider without api_key or clear_api_key returns 422 and leaves settings unchanged" do
    save_settings
    assert_response :success
    original = AiSettings.instance.attributes.slice("provider", "base_url", "model", "updated_by_id", "last_changed_fields")

    [
      { base_url: "https://attacker.example/api/v1" },
      { base_url: "https://attacker.example/api/v1", api_key: "   " },
      { provider: "google" },
      { provider: "anthropic_compatible", base_url: "https://api.anthropic.com" }
    ].each do |attrs|
      put "/v2/admin/ai_settings", params: attrs, headers: @admin_headers, as: :json
      assert_response :unprocessable_content
      assert_equal V2AdminController::INVALID_AI_SETTINGS_MESSAGE, JSON.parse(response.body)["error"]
      assert_equal "ai_api_key_required_on_endpoint_change", JSON.parse(response.body)["error_code"]
      assert_no_secret_leak response.body

      current = AiSettings.instance
      assert_equal original, current.attributes.slice("provider", "base_url", "model", "updated_by_id", "last_changed_fields")
      assert_equal SYNTHETIC_KEY, current.api_key
    end
  end

  test "changing base_url or provider succeeds with a new api_key or clear_api_key" do
    save_settings
    assert_response :success

    put "/v2/admin/ai_settings",
        params: { base_url: "https://api.other-provider.example/v1", api_key: "synthetic-rotated-key" },
        headers: @admin_headers, as: :json
    assert_response :success
    assert_equal "https://api.other-provider.example/v1", AiSettings.instance.base_url
    assert_equal "synthetic-rotated-key", AiSettings.instance.api_key

    put "/v2/admin/ai_settings",
        params: { provider: "google", api_key: "synthetic-google-key" },
        headers: @admin_headers, as: :json
    assert_response :success
    assert_equal "google", AiSettings.instance.provider
    assert_nil AiSettings.instance.base_url
    assert_equal "synthetic-google-key", AiSettings.instance.api_key

    put "/v2/admin/ai_settings",
        params: { provider: "anthropic_compatible", base_url: "https://api.anthropic.com", clear_api_key: true },
        headers: @admin_headers, as: :json
    assert_response :success
    assert_equal "anthropic_compatible", AiSettings.instance.provider
    assert_equal "https://api.anthropic.com", AiSettings.instance.base_url
    assert_nil AiSettings.instance.api_key
    assert_equal false, JSON.parse(response.body)["api_key_configured"]
  end

  test "benign base_url formatting differences preserve the stored key and no-op audit fields" do
    save_settings
    assert_response :success
    before = AiSettings.instance
    original = { updated_by_id: before.updated_by_id, updated_at: before.updated_at,
                 last_changed_fields: before.last_changed_fields }

    put "/v2/admin/ai_settings",
        params: { provider: "openai_compatible", base_url: "HTTPS://OpenRouter.AI:443/api/v1/",
                  model: "synthetic/free-model" },
        headers: @admin_headers, as: :json
    assert_response :success
    after_noop = AiSettings.instance
    assert_equal original, { updated_by_id: after_noop.updated_by_id, updated_at: after_noop.updated_at,
                             last_changed_fields: after_noop.last_changed_fields }
    assert_equal SYNTHETIC_KEY, after_noop.api_key

    put "/v2/admin/ai_settings",
        params: { base_url: "#{VALID_URL}/", model: "synthetic/formatted-model" },
        headers: @admin_headers, as: :json
    assert_response :success
    assert_equal "synthetic/formatted-model", AiSettings.instance.model
    assert_equal SYNTHETIC_KEY, AiSettings.instance.api_key
  end

  test "AiSettings model rejects direct provider or base_url changes without changing or clearing api_key" do
    save_settings
    assert_response :success

    settings = AiSettings.instance
    assert_not settings.update(base_url: "https://attacker.example/v1")
    assert_includes settings.errors[:api_key], "invalida"
    assert_equal VALID_URL, AiSettings.instance.base_url
    assert_equal SYNTHETIC_KEY, AiSettings.instance.api_key

    settings = AiSettings.instance
    assert_not settings.update(provider: "google", base_url: nil)
    assert_includes settings.errors[:api_key], "invalida"
    assert_equal "openai_compatible", AiSettings.instance.provider
    assert_equal SYNTHETIC_KEY, AiSettings.instance.api_key

    settings = AiSettings.instance
    assert settings.update(model: "synthetic/direct-model")
    assert_equal SYNTHETIC_KEY, AiSettings.instance.api_key

    settings = AiSettings.instance
    assert settings.update(base_url: "#{VALID_URL}/")
    assert_equal SYNTHETIC_KEY, AiSettings.instance.api_key

    settings = AiSettings.instance
    assert settings.update(base_url: "https://api.other-provider.example/v1", api_key: "synthetic-direct-key")
    assert_equal "synthetic-direct-key", AiSettings.instance.api_key

    settings = AiSettings.instance
    assert settings.update(provider: "google", base_url: nil, api_key: nil)
    assert_equal "google", AiSettings.instance.provider
    assert_nil AiSettings.instance.api_key
  end

  test "audit trail records who, when and field names only, never values" do
    save_settings
    assert_response :success
    settings = AiSettings.instance
    assert_equal @admin.id, settings.updated_by_id
    assert_not_nil settings.updated_at
    assert_equal %w[provider base_url model api_key], JSON.parse(settings.last_changed_fields)

    put "/v2/admin/ai_settings", params: { model: "synthetic/updated-model" },
        headers: @admin_headers, as: :json
    assert_response :success
    assert_equal [ "model" ], JSON.parse(AiSettings.instance.last_changed_fields)
    assert_no_secret_leak AiSettings.instance.last_changed_fields
  end

  test "a no-op PUT by another admin does not rewrite audit attribution or timestamp" do
    save_settings
    assert_response :success
    before = AiSettings.instance
    original = { updated_by_id: before.updated_by_id, updated_at: before.updated_at,
                 last_changed_fields: before.last_changed_fields }

    other_admin = User.create!(email: "ai-admin-3@example.com", password: "password123",
                               username: "aiadmin3", role: :admin)
    other_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: other_admin.id)}" }
    put "/v2/admin/ai_settings",
        params: { provider: "openai_compatible", base_url: VALID_URL,
                  model: "synthetic/free-model" },
        headers: other_headers, as: :json
    assert_response :success

    after = AiSettings.instance
    assert_equal original, { updated_by_id: after.updated_by_id, updated_at: after.updated_at,
                             last_changed_fields: after.last_changed_fields }
  end

  test "only admins can read, update or test AI settings" do
    get "/v2/admin/ai_settings", headers: @player_headers
    assert_response :forbidden
    get "/v2/admin/ai_settings"
    assert_response :unauthorized

    put "/v2/admin/ai_settings", params: { model: "x" }, headers: @player_headers, as: :json
    assert_response :forbidden
    put "/v2/admin/ai_settings", params: { model: "x" }, as: :json
    assert_response :unauthorized

    post "/v2/admin/ai_settings/test", headers: @player_headers, as: :json
    assert_response :forbidden
    post "/v2/admin/ai_settings/test", as: :json
    assert_response :unauthorized
    assert_not AiSettings.instance.persisted?
  end

  test "test endpoint performs one tiny completion and returns neutral success or error" do
    save_settings
    assert_response :success

    stub = stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .with(headers: { "Authorization" => "Bearer #{SYNTHETIC_KEY}" })
      .to_return(status: 200, body: { choices: [ { message: { content: '{"ok":true}' } } ] }.to_json)

    post "/v2/admin/ai_settings/test", headers: @admin_headers, as: :json
    assert_response :success
    assert_equal true, JSON.parse(response.body)["ok"]
    assert_requested stub, times: 1

    WebMock.reset!
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 401, body: "sensitive provider body with #{SYNTHETIC_KEY}")

    post "/v2/admin/ai_settings/test", headers: @admin_headers, as: :json
    assert_response :service_unavailable
    json = JSON.parse(response.body)
    assert_equal false, json["ok"]
    assert_no_secret_leak response.body
    refute_includes json["message"], "sensitive"
  end

  test "test endpoint uses fail-fast timeouts and zero retries on transient provider failure" do
    save_settings
    assert_response :success

    stub = stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 503, body: "upstream busy")

    post "/v2/admin/ai_settings/test", headers: @admin_headers, as: :json
    assert_response :service_unavailable
    assert_equal false, JSON.parse(response.body)["ok"]
    assert_requested stub, times: 1
  end

  test "update and test endpoints are rate limited per admin" do
    @store = ActiveSupport::Cache::MemoryStore.new
    ApplicationController.rate_limit_store = @store
    10.times do
      post "/v2/admin/ai_settings/test", headers: @admin_headers, as: :json
      assert_response :service_unavailable
    end
    post "/v2/admin/ai_settings/test", headers: @admin_headers, as: :json
    assert_response :too_many_requests

    other_admin = User.create!(email: "ai-admin-2@example.com", password: "password123",
                               username: "aiadmin2", role: :admin)
    other_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: other_admin.id)}" }
    post "/v2/admin/ai_settings/test", headers: other_headers, as: :json
    assert_response :service_unavailable
  ensure
    ApplicationController.rate_limit_store = nil
  end
end
