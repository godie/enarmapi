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

  setup do
    # DNS sintetico publico: las pruebas no resuelven nombres reales.
    Resolv.stubs(:getaddresses).returns([ "93.184.216.34" ])
    @slept = []
    @sleeper = ->(seconds) { @slept << seconds }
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
    stub = stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .with(headers: { "Authorization" => "Bearer synthetic-test-key", "Content-Type" => "application/json" }) do |req|
        body = JSON.parse(req.body)
        assert_equal "synthetic/free-model", body["model"]
        assert_equal "json_object", body.dig("response_format", "type")
        assert_equal "Pregunta sintetica", body.dig("messages", 0, "content")
      end
      .to_return(status: 200, body: { choices: [ { message: { content: "```json\n{\"ok\":true}\n```" } } ] }.to_json,
                 headers: { "Content-Type" => "application/json" })

    provider = AiProvider.from_env(provider_env, sleeper: @sleeper)
    assert_equal({ "ok" => true }, AiProvider.parse_json(provider.generate_text("Pregunta sintetica")))
    assert_requested stub
    assert_empty @slept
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

    provider = AiProvider.from_env(env, sleeper: @sleeper)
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

    provider = AiProvider.from_env(provider_env, sleeper: @sleeper)
    assert_equal({ "exam_name" => "x" }, AiProvider.parse_json(provider.generate_text("PDF", pdf_bytes: "%PDF-1.4 synthetic")))
  end

  test "bounded retries compute delays via injected sleeper without NameError" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 429, body: "rate limited")
      .to_return(status: 503, body: "busy")
      .to_return(status: 200, body: { choices: [ { message: { content: '{"ok":true}' } } ] }.to_json)

    provider = AiProvider.from_env(provider_env, sleeper: @sleeper)
    assert_equal({ "ok" => true }, AiProvider.parse_json(provider.generate_text("PREGUNTA-SENSITIVA")))
    assert_requested(:post, "https://openrouter.ai/api/v1/chat/completions", times: 3)
    assert_equal [ 0.5, 1.0 ], @slept
  end

  test "non-retryable errors stop immediately" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 401, body: "unauthorized")

    provider = AiProvider.from_env(provider_env, sleeper: @sleeper)
    error = assert_raises(AiProvider::ProviderError) { provider.generate_text("Q") }
    assert_equal AiProvider::ERROR_MESSAGE, error.message
    assert_requested(:post, "https://openrouter.ai/api/v1/chat/completions", times: 1)
    assert_empty @slept
  end

  test "response body over the byte cap is rejected with a neutral error" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 200, body: "x" * (AiProvider::MAX_RESPONSE_BYTES + 1))

    provider = AiProvider.from_env(provider_env, sleeper: @sleeper)
    error = assert_raises(AiProvider::ProviderError) { provider.generate_text("Q") }
    assert_equal AiProvider::ERROR_MESSAGE, error.message
  end

  test "HTTP 500 is retried with bounded attempts" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 500, body: "internal")
      .to_return(status: 500, body: "internal")
      .to_return(status: 500, body: "internal")

    provider = AiProvider.from_env(provider_env, sleeper: @sleeper)
    assert_raises(AiProvider::ProviderError) { provider.generate_text("Q") }
    assert_requested(:post, "https://openrouter.ai/api/v1/chat/completions", times: 3)
    assert_equal [ 0.5, 1.0 ], @slept
  end

  test "chunked response without Content-Length over the cap is rejected while accumulating" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 200,
                 body_chunks: [ "x" * 600_000, "x" * 600_000 ],
                 headers: { "Content-Type" => "application/json" })

    provider = AiProvider.from_env(provider_env, sleeper: @sleeper)
    error = assert_raises(AiProvider::ProviderError) { provider.generate_text("Q") }
    assert_equal AiProvider::ERROR_MESSAGE, error.message
  end

  test "Google path caps oversized response content before parsing" do
    ENV["GOOGLE_API_KEY"] = "synthetic-google-key"
    fake_client = Object.new
    fake_client.define_singleton_method(:generate_content) do |_payload|
      Struct.new(:content).new("x" * (AiProvider::MAX_RESPONSE_BYTES + 1))
    end
    AiProvider.stubs(:client).returns(fake_client)

    provider = AiProvider.from_env({ "GOOGLE_API_KEY" => "synthetic-google-key" }, sleeper: @sleeper)
    error = assert_raises(AiProvider::ProviderError) { provider.generate_text("Q") }
    assert_equal AiProvider::ERROR_MESSAGE, error.message
  end

  test "the default base URL path works end to end for OpenRouter and Anthropic" do
    [ [ "openai_compatible", "https://openrouter.ai/api/v1/chat/completions",
        { choices: [ { message: { content: '{"ok":"openrouter"}' } } ] } ],
      [ "anthropic_compatible", "https://api.anthropic.com/v1/messages",
        { content: [ { type: "text", text: '{"ok":"anthropic"}' } ] } ] ].each do |provider_name, url, body|
      env = { "AI_PROVIDER" => provider_name, "AI_API_KEY" => "synthetic-test-key" }
      stub_request(:post, url).to_return(status: 200, body: body.to_json)

      provider = AiProvider.from_env(env, sleeper: @sleeper)
      result = AiProvider.parse_json(provider.generate_text("Pregunta sintetica"))
      assert_equal "ok", result.keys.first
      assert_requested(:post, url)
    end
  end

  test "DNS rebinding: retries reuse the same pinned IP and resolve DNS once" do
    # Primera resolucion publica; una segunda resolucion daria una IP privada.
    Resolv.expects(:getaddresses).with("openrouter.ai").once.returns([ "93.184.216.34" ])
    pinned = []
    Net::HTTP.any_instance.stubs(:ipaddr=).with { |ip| pinned << ip; true }

    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 500, body: "busy")
      .to_return(status: 200, body: { choices: [ { message: { content: '{"ok":true}' } } ] }.to_json)

    provider = AiProvider.from_env(provider_env, sleeper: @sleeper)
    assert_equal({ "ok" => true }, AiProvider.parse_json(provider.generate_text("Q")))
    assert_equal [ "93.184.216.34", "93.184.216.34" ], pinned,
                 "todos los intentos deben anclar la misma IP validada"
  end

  test "SSRF: private, loopback, link-local and unspecified literals are rejected" do
    bad = [ "127.0.0.1", "localhost", "169.254.169.254", "10.0.0.1", "192.168.1.1",
            "172.16.0.1", "0.0.0.0", "[::1]", "[fc00::1]", "[fe80::1]", "[::]",
            "[::ffff:127.0.0.1]", "[::ffff:169.254.169.254]", "[::ffff:10.0.0.1]",
            "[::ffff:0:0]", "[64:ff9b::10.0.0.1]", "[2002:0a00:0001::]" ]
    bad.each do |host|
      env = provider_env("AI_BASE_URL" => "https://#{host}/v1")
      assert_raises(AiProvider::NotConfigured, "debe rechazar #{host}") do
        AiProvider.from_env(env, sleeper: @sleeper)
      end
    end
  end

  test "SSRF: hostnames resolving to private addresses are rejected" do
    [ "10.1.2.3", "169.254.169.254", "::1", "fd00::1",
      "::ffff:127.0.0.1", "::ffff:169.254.169.254", "::ffff:10.0.0.1" ].each do |address|
      Resolv.stubs(:getaddresses).returns([ address ])
      assert_raises(AiProvider::NotConfigured, "debe rechazar DNS -> #{address}") do
        AiProvider.from_env(provider_env, sleeper: @sleeper)
      end
    end
  end

  test "SSRF: http in production, userinfo and invalid explicit URLs are rejected without fallback" do
    assert_raises(AiProvider::NotConfigured) do
      Rails.env.stub(:production?, true) do
        AiProvider.from_env(provider_env("AI_BASE_URL" => "http://openrouter.ai/api/v1"), sleeper: @sleeper)
      end
    end

    [ "https://user:pass@openrouter.ai/api/v1", "https://openrouter.ai/api/v1?x=1",
      "not-a-url", "https://openrouter.ai:99999/v1" ].each do |url|
      assert_raises(AiProvider::NotConfigured, "debe rechazar #{url}") do
        AiProvider.from_env(provider_env("AI_BASE_URL" => url), sleeper: @sleeper)
      end
    end
  end

  test "per-attempt timeouts and total retry budget stop retries once budget is exhausted" do
    now = 0.0
    clock = -> { now }
    slept = []
    sleeper = lambda do |seconds|
      slept << seconds
      now += seconds
    end

    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return do
        now += 7.0
        { status: 503, body: "busy" }
      end

    provider = AiProvider.from_env(
      provider_env,
      sleeper: sleeper,
      clock: clock,
      open_timeout: 5,
      read_timeout: 10,
      max_retries: 3,
      total_timeout: 10
    )

    error = assert_raises(AiProvider::TransientProviderError) { provider.generate_text("Q") }
    assert_equal AiProvider::ERROR_MESSAGE, error.message
    # First attempt used 7s (3s left > 0.5s delay -> retries once), second attempt used 7s (exceeded 10s budget -> stops)
    assert_requested(:post, "https://openrouter.ai/api/v1/chat/completions", times: 2)
    assert_equal [ 0.5 ], slept
  end

  test "stalled provider request fails within configured timeout with neutral error" do
    observed_open = nil
    observed_read = nil
    Net::HTTP.any_instance.stubs(:open_timeout=).with { |v| observed_open = v; true }
    Net::HTTP.any_instance.stubs(:read_timeout=).with { |v| observed_read = v; true }

    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions").to_timeout

    provider = AiProvider.from_env(
      provider_env,
      sleeper: @sleeper,
      open_timeout: 5,
      read_timeout: 8,
      max_retries: 0,
      total_timeout: 13
    )

    error = assert_raises(AiProvider::TransientProviderError) { provider.generate_text("Q") }
    assert_equal AiProvider::ERROR_MESSAGE, error.message
    assert_in_delta 5, observed_open, 0.1
    assert_in_delta 8, observed_read, 0.1
    assert_empty @slept
  end

  test "google provider propagates timeouts to Gemini client and rescues Faraday::TimeoutError" do
    captured_timeouts = nil
    fake_client = Object.new
    fake_client.define_singleton_method(:generate_content) do |_payload|
      raise Faraday::TimeoutError, "execution expired"
    end

    AiProvider.stubs(:client).with do |kwargs|
      captured_timeouts = kwargs.slice(:open_timeout, :read_timeout)
      true
    end.returns(fake_client)

    provider = AiProvider.from_env(
      { "GOOGLE_API_KEY" => "synthetic-google-key" },
      sleeper: @sleeper,
      open_timeout: 5,
      read_timeout: 8,
      max_retries: 0,
      total_timeout: 13
    )

    error = assert_raises(AiProvider::TransientProviderError) { provider.generate_text("Q") }
    assert_equal AiProvider::ERROR_MESSAGE, error.message
    assert_in_delta 5, captured_timeouts[:open_timeout], 0.1
    assert_in_delta 8, captured_timeouts[:read_timeout], 0.1
  end

  test "a slow successful HTTP response is bounded by the total wall-clock deadline" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return do
        sleep 0.4
        { status: 200,
          body: { choices: [ { message: { content: "{\"ok\":true}" } } ] }.to_json,
          headers: { "Content-Type" => "application/json" } }
      end

    provider = AiProvider.from_env(provider_env, sleeper: @sleeper,
                                   open_timeout: 5, read_timeout: 8, max_retries: 0, total_timeout: 0.05)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(AiProvider::TransientProviderError) { provider.generate_text("Q") }
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    assert_equal AiProvider::ERROR_MESSAGE, error.message
    assert_operator elapsed, :<, 0.3, "la respuesta lenta debio cortarse en el presupuesto total"
  end

  test "a slow successful Google response is bounded by the total wall-clock deadline" do
    fake_client = Object.new
    fake_client.define_singleton_method(:generate_content) do |_payload|
      sleep 0.4
      Struct.new(:content).new("{\"ok\":true}")
    end
    AiProvider.stubs(:client).returns(fake_client)

    provider = AiProvider.from_env({ "GOOGLE_API_KEY" => "synthetic-google-key" },
                                   sleeper: @sleeper, open_timeout: 5, read_timeout: 8,
                                   max_retries: 0, total_timeout: 0.05)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(AiProvider::TransientProviderError) { provider.generate_text("Q") }
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    assert_equal AiProvider::ERROR_MESSAGE, error.message
    assert_operator elapsed, :<, 0.3, "la respuesta lenta debio cortarse en el presupuesto total"
  end

  test "max_retries zero disables retries on retryable HTTP statuses" do
    stub_request(:post, "https://openrouter.ai/api/v1/chat/completions")
      .to_return(status: 503, body: "busy")

    provider = AiProvider.from_env(
      provider_env,
      sleeper: @sleeper,
      open_timeout: 5,
      read_timeout: 8,
      max_retries: 0,
      total_timeout: 13
    )

    assert_raises(AiProvider::TransientProviderError) { provider.generate_text("Q") }
    assert_requested(:post, "https://openrouter.ai/api/v1/chat/completions", times: 1)
    assert_empty @slept
  end

  test "AiProvider.client passes explicit Faraday open and read timeouts to Gemini.new" do
    captured_config = nil
    fake_client = Object.new

    Gemini.stub(:new, ->(config) { captured_config = config; fake_client }) do
      client = AiProvider.client(model: "gemini-1.5-flash", api_key: "synthetic-key")
      assert_equal fake_client, client
    end

    request_opts = captured_config.dig(:options, :connection, :request)
    assert_equal AiProvider::OPEN_TIMEOUT, request_opts[:open_timeout]
    assert_equal AiProvider::READ_TIMEOUT, request_opts[:read_timeout]
    assert_equal AiProvider::READ_TIMEOUT, request_opts[:timeout]

    Gemini.stub(:new, ->(config) { captured_config = config; fake_client }) do
      AiProvider.client(
        model: "gemini-1.5-flash",
        api_key: "synthetic-key",
        open_timeout: 5,
        read_timeout: 8
      )
    end

    custom_opts = captured_config.dig(:options, :connection, :request)
    assert_equal 5, custom_opts[:open_timeout]
    assert_equal 8, custom_opts[:read_timeout]
    assert_equal 8, custom_opts[:timeout]
  end
end
