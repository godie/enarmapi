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

  test "falls back to canonical default origin when APP_URL is unset or blank" do
    [ nil, "", "   " ].each do |blank_value|
      if blank_value.nil?
        ENV.delete("APP_URL")
      else
        ENV["APP_URL"] = blank_value
      end

      get "/reset-password", params: { token: "tok123" }

      assert_response :redirect
      assert_equal "#{FrontendUrl::DEFAULT_ORIGIN}/reset-password#token=tok123", response.redirect_url
    end
  end

  test "returns 503 with fixed diagnostic when APP_URL is invalid" do
    invalid_urls = [
      "javascript:alert(1)",
      "ftp://evil.example.com",
      "//evil.example.com",
      "https://user:pass@evil.example.com",
      "https://@evil.example.com",
      "https://evil.example.com?",
      "https://evil.example.com#frag",
      "https://evil.example.com/extra?foo=bar",
      "http://evil.example.com",
      "https://evil.example.com:",
      "https://evil.example.com:65536",
      "https://evil..example.com"
    ]

    invalid_urls.each do |invalid_url|
      ENV["APP_URL"] = invalid_url

      get "/reset-password", params: { token: "tok123" }

      assert_response :service_unavailable
      assert_equal ApplicationController::FRONTEND_ORIGIN_UNAVAILABLE_ERROR, json_response["error"]
    end
  end

  test "returns 503 in production when APP_URL uses loopback HTTP" do
    ENV["APP_URL"] = "http://localhost:5173"
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))

    get "/reset-password", params: { token: "tok123" }

    assert_response :service_unavailable
    assert_equal ApplicationController::FRONTEND_ORIGIN_UNAVAILABLE_ERROR, json_response["error"]
  end
end
