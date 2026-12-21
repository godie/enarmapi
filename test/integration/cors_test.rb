require "test_helper"

class CorsTest < ActionDispatch::IntegrationTest
  test "allows OPTIONS preflight requests from an allowed origin with Authorization header" do
    origin = "http://localhost:5173"

    process :options, "/up", headers: {
      "Origin" => origin,
      "Access-Control-Request-Method" => "GET",
      "Access-Control-Request-Headers" => "Authorization"
    }

    assert_response :ok
    assert_equal origin, response.headers["Access-Control-Allow-Origin"]
    assert_includes response.headers["Access-Control-Allow-Headers"], "Authorization"
  end

  test "allows OPTIONS preflight requests for PUT, PATCH, and DELETE methods" do
    origin = "http://localhost:5173"

    %w[PUT PATCH DELETE].each do |method|
      process :options, "/up", headers: {
        "Origin" => origin,
        "Access-Control-Request-Method" => method,
        "Access-Control-Request-Headers" => "Authorization"
      }

      assert_response :ok
      assert_equal origin, response.headers["Access-Control-Allow-Origin"]
      assert_includes response.headers["Access-Control-Allow-Methods"], method
      assert_includes response.headers["Access-Control-Allow-Headers"], "Authorization"
    end
  end

  test "allows GET requests from allowed local origins" do
    %w[http://localhost:5173 http://127.0.0.1:5173].each do |origin|
      get "/up", headers: { "Origin" => origin }

      assert_response :ok
      assert_equal origin, response.headers["Access-Control-Allow-Origin"]
    end
  end

  test "omits Access-Control-Allow-Origin on GET without Origin header" do
    get "/up"

    assert_response :ok
    assert_nil response.headers["Access-Control-Allow-Origin"]
  end

  test "omits Access-Control-Allow-Origin on OPTIONS preflight from disallowed origin" do
    process :options, "/up", headers: {
      "Origin" => "https://example.invalid",
      "Access-Control-Request-Method" => "GET",
      "Access-Control-Request-Headers" => "Authorization"
    }

    assert_nil response.headers["Access-Control-Allow-Origin"]
  end

  test "omits Access-Control-Allow-Origin on GET from disallowed origin" do
    get "/up", headers: { "Origin" => "https://example.invalid" }

    assert_response :ok
    assert_nil response.headers["Access-Control-Allow-Origin"]
  end

  test "CorsOrigins falls back to default origin when CORS_ORIGINS and APP_URL are unset" do
    assert_equal [ FrontendUrl::DEFAULT_ORIGIN ],
      CorsOrigins.allowed({}, include_local: false)
  end

  test "CorsOrigins falls back to APP_URL when CORS_ORIGINS is unset or blank" do
    assert_equal [ "https://staging.godieboy.com" ],
      CorsOrigins.allowed({ "APP_URL" => "https://staging.godieboy.com/" }, include_local: false)

    assert_equal [ "https://staging.godieboy.com" ],
      CorsOrigins.allowed({ "CORS_ORIGINS" => "   ", "APP_URL" => "https://staging.godieboy.com" }, include_local: false)
  end

  test "CorsOrigins parses comma-separated origins, strips whitespace and trailing slashes, and rejects wildcard" do
    env = {
      "CORS_ORIGINS" => " https://enarm.godieboy.com/ , https://preview.godieboy.com/// , * , ",
      "APP_URL" => "https://ignored.example.com"
    }

    assert_equal [ "https://enarm.godieboy.com", "https://preview.godieboy.com" ],
      CorsOrigins.allowed(env, include_local: false)
  end

  test "CorsOrigins returns no configured origins when CORS_ORIGINS contains only wildcard" do
    assert_equal [], CorsOrigins.allowed({ "CORS_ORIGINS" => "*" }, include_local: false)
    assert_equal CorsOrigins::LOCAL_DEV_ORIGINS,
      CorsOrigins.allowed({ "CORS_ORIGINS" => " * , * " }, include_local: true)
  end

  test "CorsOrigins skips malformed origins via FrontendUrl without raising and normalizes valid entries" do
    env = {
      "CORS_ORIGINS" => "https://ENARM.GODIEBOY.COM:443/, https://user:pass@enarm.godieboy.com, https://enarm.godieboy.com/path, javascript:alert(1), http://evil.example.com"
    }

    assert_equal [ FrontendUrl::DEFAULT_ORIGIN ],
      CorsOrigins.allowed(env, include_local: false)
  end

  test "CorsOrigins enforces FrontendUrl HTTPS policy in production" do
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))

    env = { "CORS_ORIGINS" => "http://localhost:5173, https://enarm.godieboy.com/" }

    assert_equal [ FrontendUrl::DEFAULT_ORIGIN ], CorsOrigins.allowed(env)
  end

  test "CorsOrigins appends local Vite origins only in development and test" do
    env = { "APP_URL" => "https://enarm.godieboy.com" }

    assert_equal [ "https://enarm.godieboy.com" ],
      CorsOrigins.allowed(env, include_local: false)

    assert_equal [ "https://enarm.godieboy.com", "http://localhost:5173", "http://127.0.0.1:5173" ],
      CorsOrigins.allowed(env, include_local: true)
  end

  test "CorsOrigins deduplicates local origins when already listed" do
    env = { "CORS_ORIGINS" => "http://localhost:5173/" }

    assert_equal [ "http://localhost:5173", "http://127.0.0.1:5173" ],
      CorsOrigins.allowed(env, include_local: true)
  end
end
