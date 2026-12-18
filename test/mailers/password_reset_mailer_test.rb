require "test_helper"

class PasswordResetMailerTest < ActionMailer::TestCase
  fixtures :users

  setup do
    @user = users(:user_one)
    @original_app_url = ENV["APP_URL"]
  end

  teardown do
    ENV["APP_URL"] = @original_app_url
  end

  test "generates a direct frontend reset link with token in the URL fragment" do
    ENV["APP_URL"] = "https://enarm.example.com/"

    mail = PasswordResetMailer.reset_password(@user, "abc+123/xyz=")

    assert_equal [ @user.email ], mail.to
    expected_url = "https://enarm.example.com/reset-password#token=abc%2B123%2Fxyz%3D"

    assert_includes mail.html_part.body.decoded, expected_url
    assert_includes mail.text_part.body.decoded, expected_url
    refute_includes mail.html_part.body.decoded, "?token="
    refute_includes mail.text_part.body.decoded, "?token="
  end

  test "falls back to the default frontend origin when APP_URL is invalid" do
    ENV["APP_URL"] = "javascript:alert(1)"

    mail = PasswordResetMailer.reset_password(@user, "safe-token")
    expected_url = "#{FrontendUrl::DEFAULT_ORIGIN}/reset-password#token=safe-token"

    assert_includes mail.html_part.body.decoded, expected_url
    assert_includes mail.text_part.body.decoded, expected_url
  end

  test "enforces the expected HTTPS frontend origin in production" do
    Rails.env.stub(:production?, true) do
      [ "http://enarm.godieboy.com", "https://evil.example.com" ].each do |unexpected_url|
        ENV["APP_URL"] = unexpected_url

        mail = PasswordResetMailer.reset_password(@user, "prod-token")
        expected_url = "#{FrontendUrl::DEFAULT_ORIGIN}/reset-password#token=prod-token"

        assert_includes mail.html_part.body.decoded, expected_url
        assert_includes mail.text_part.body.decoded, expected_url
      end
    end
  end
end
