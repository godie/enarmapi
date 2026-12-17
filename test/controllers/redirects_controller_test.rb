require "test_helper"

class RedirectsControllerTest < ActionDispatch::IntegrationTest
  test "redirects reset password token in URL fragment" do
    original_app_url = ENV["APP_URL"]
    ENV["APP_URL"] = "https://enarm.example.com/"

    get "/reset-password", params: { token: "abc+123/xyz=" }

    assert_response :redirect
    assert_equal "https://enarm.example.com/reset-password#token=abc%2B123%2Fxyz%3D", response.redirect_url
    refute_includes response.redirect_url, "?token="
  ensure
    ENV["APP_URL"] = original_app_url
  end
end
