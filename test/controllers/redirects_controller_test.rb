require "test_helper"

class RedirectsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @original_app_url = ENV["APP_URL"]
  end

  teardown do
    ENV["APP_URL"] = @original_app_url
  end

  test "redirects reset password token in URL fragment" do
    ENV["APP_URL"] = "https://enarm.example.com/"

    get "/reset-password", params: { token: "abc+123/xyz=" }

    assert_response :redirect
    assert_equal "https://enarm.example.com/reset-password#token=abc%2B123%2Fxyz%3D", response.redirect_url
    refute_includes response.redirect_url, "?token="
  end

  test "preserves non-default port on valid APP_URL origin" do
    ENV["APP_URL"] = "http://localhost:5173/"

    get "/reset-password", params: { token: "dev-token" }

    assert_response :redirect
    assert_equal "http://localhost:5173/reset-password#token=dev-token", response.redirect_url
  end

  test "falls back to default origin when APP_URL is blank or invalid" do
    invalid_urls = [
      "",
      "javascript:alert(1)",
      "ftp://evil.example.com",
      "//evil.example.com",
      "https://user:pass@evil.example.com",
      "https://evil.example.com/extra?foo=bar"
    ]

    invalid_urls.each do |invalid_url|
      ENV["APP_URL"] = invalid_url

      get "/reset-password", params: { token: "tok123" }

      assert_response :redirect
      assert_equal "#{FrontendUrl::DEFAULT_ORIGIN}/reset-password#token=tok123", response.redirect_url
    end
  end

  test "enforces the expected HTTPS frontend origin in production" do
    non_production_origins = [
      "http://enarm.godieboy.com",
      "http://localhost:5173",
      "https://evil.example.com",
      "https://enarm.godieboy.com:8443"
    ]

    Rails.env.stub(:production?, true) do
      ENV["APP_URL"] = "https://enarm.godieboy.com/"
      get "/reset-password", params: { token: "prod-tok" }
      assert_response :redirect
      assert_equal "#{FrontendUrl::DEFAULT_ORIGIN}/reset-password#token=prod-tok", response.redirect_url

      non_production_origins.each do |unexpected_url|
        ENV["APP_URL"] = unexpected_url
        get "/reset-password", params: { token: "prod-tok" }
        assert_response :redirect
        assert_equal "#{FrontendUrl::DEFAULT_ORIGIN}/reset-password#token=prod-tok", response.redirect_url
      end
    end
  end
end
