require "test_helper"
require Rails.root.join("app/services/ai_provider")

# Proveedores configurables por ENV, sin claves reales ni llamadas de red.
# Ver enarmapi#223.
class AiProviderTest < ActiveSupport::TestCase
  def provider_env(extra = {})
    {
      "AI_PROVIDER" => "openai_compatible",
      "AI_API_KEY" => "synthetic-test-key",
      "AI_BASE_URL" => "https://openrouter.ai/api/v1",
      "AI_MODEL" => "synthetic/free-model"
    }.merge(extra)
  end

  test "google remains the default and keeps GOOGLE_API_KEY back-compat" do
    provider = AiProvider.from_env({ "GOOGLE_API_KEY" => "synthetic-google-key" })
    assert_equal "google", provider.name
    assert_equal "gemini-1.5-flash", provider.model
    assert AiProvider.configured?({ "GOOGLE_API_KEY" => "synthetic-google-key" })
    assert_not AiProvider.configured?({})
  end

  test "not configured raises a fixed diagnostic without values" do
    error = assert_raises(AiProvider::NotConfigured) { AiProvider.from_env({}) }
    assert_equal AiProvider::NOT_CONFIGURED_MESSAGE, error.message
    assert_not_includes error.message, "GOOGLE_API_KEY"
    assert_not_includes error.message, "AI_API_KEY"

    assert_raises(AiProvider::NotConfigured) do
      AiProvider.from_env({ "AI_PROVIDER" => "unknown", "AI_API_KEY" => "x" })
    end
  end

  test "OpenRouter OpenAI-compatible chat completions payload and strict JSON" do
    env = provider_env
    stub = stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .with(headers: { "Authorization" => "Bearer synthetic-test-key", "Content-Type" => "application/json" }) do |req|
        body = JSON.parse(req.body)
        assert_equal "synthetic/free-model", body["model"]
        assert_equal "json_object", body.dig("response_format", "type")
        assert_equal "Pregunta sintetica", body.dig("messages", 0, "content")
      end
      .to_return(status: 200, body: { choices: [ { message: { content: "```json\n{\"ok\":true}\n```" } } ] }.to_json,
                 headers: { "Content-Type" => "application/json" })

    provider = AiProvider.from_env(env)
    assert_equal({ "ok" => true }, AiProvider.parse_json(provider.generate_text("Pregunta sintetica")))
    assert_requested stub
  end

  test "Anthropic-compatible messages payload" do
    env = provider_env("AI_PROVIDER" => "anthropic_compatible",
                       "AI_BASE_URL" => "https://api.anthropic.com",
                       "AI_API_KEY" => "synthetic-anthropic-key",
                       "AI_MODEL" => "synthetic-claude")
    stub = stub_request(:post, "https://api.anthropic.com/v1/messages")
      .with(headers: { "x-api-key" => "synthetic-anthropic-key", "anthropic-version" => "2023-06-01" }) do |req|
        body = JSON.parse(req.body)
        assert_equal "synthetic-claude", body["model"]
        assert_equal "text", body.dig("messages", 0, "content", 0, "type")
      end
      .to_return(status: 200, body: { content: [ { type: "text", text: '{"ok":true}' } ] }.to_json,
                 headers: { "Content-Type" => "application/json" })

    provider = AiProvider.from_env(env)
    assert_equal({ "ok" => true }, AiProvider.parse_json(provider.generate_text("Pregunta sintetica")))
    assert_requested stub
  end

  test "PDF bytes are attached for OpenAI-compatible providers" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .with { |req|
        content = JSON.parse(req.body).dig("messages", 0, "content")
        content.is_a?(Array) && content.last.dig("file", "file_data").start_with?("data:application/pdf;base64,")
      }
      .to_return(status: 200, body: { choices: [ { message: { content: '{"exam_name":"x"}' } } ] }.to_json)

    provider = AiProvider.from_env(provider_env)
    assert_equal({ "exam_name" => "x" }, AiProvider.parse_json(provider.generate_text("PDF", pdf_bytes: "%PDF-1.4 synthetic")))
  end

  test "bounded retries on transient failures and no logging of keys or prompts" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 429, body: "rate limited")
      .to_return(status: 429, body: "rate limited")
      .to_return(status: 200, body: { choices: [ { message: { content: '{"ok":true}' } } ] }.to_json)

    logged = []
    Rails.logger.stubs(:error).with { |msg| logged << msg.to_s; true }
    provider = AiProvider.from_env(provider_env)
    assert_equal({ "ok" => true }, AiProvider.parse_json(provider.generate_text("PREGUNTA-SENSITIVA")))
    assert_requested(:post, "https://openrouter.ai/api/v1/chat/completions", times: 3)
    assert logged.empty?
  end

  test "persistent provider errors and junk JSON raise neutral fixed messages" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 503, body: "upstream error with SECRET-DETAIL")

    provider = AiProvider.from_env(provider_env)
    error = assert_raises(AiProvider::ProviderError) { provider.generate_text("PREGUNTA-SENSITIVA") }
    assert_equal AiProvider::ERROR_MESSAGE, error.message
    assert_not_includes error.message, "SECRET-DETAIL"

    assert_raises(AiProvider::InvalidResponse) { AiProvider.parse_json("esto no es JSON <html>") }
    assert_raises(AiProvider::InvalidResponse) { AiProvider.parse_json("") }
  end
end
