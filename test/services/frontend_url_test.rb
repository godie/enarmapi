require "test_helper"

class FrontendUrlTest < ActiveSupport::TestCase
  test "origin! and origin normalize trailing slashes, whitespace, host case, and default ports" do
    assert_equal "https://enarm.test", FrontendUrl.origin!("  https://ENARM.TEST///  ")
    assert_equal "https://enarm.test", FrontendUrl.origin("  https://ENARM.TEST///  ")
    assert_equal "https://enarm.test", FrontendUrl.origin!("https://enarm.test:443/")
    assert_equal "https://enarm.test:8443", FrontendUrl.origin!("https://enarm.test:8443/")
    assert_equal "http://localhost:5173", FrontendUrl.origin!("http://LOCALHOST:5173///")
    assert_equal "http://localhost:5173", FrontendUrl.origin("http://localhost:5173///")
    assert_equal "http://localhost", FrontendUrl.origin!("http://localhost:80/")
    assert_equal "http://127.0.0.1:5173", FrontendUrl.origin!("http://127.0.0.1:5173/")
    assert_equal "http://[::1]:5173", FrontendUrl.origin!("http://[::1]:5173/")
  end

  test "origin! and origin retain DEFAULT_ORIGIN when blank or nil" do
    [ nil, "", "   " ].each do |blank_value|
      assert_equal FrontendUrl::DEFAULT_ORIGIN, FrontendUrl.origin!(blank_value)
      assert_equal FrontendUrl::DEFAULT_ORIGIN, FrontendUrl.origin(blank_value)
    end
  end

  test "allows explicit loopback HTTP in development and test but rejects non-loopback HTTP" do
    %w[development test].each do |env_name|
      Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new(env_name))

      assert_equal "http://localhost", FrontendUrl.origin!("http://localhost")
      assert_equal "http://localhost:5173", FrontendUrl.origin!("http://localhost:5173")
      assert_equal "http://127.0.0.1:5173", FrontendUrl.origin!("http://127.0.0.1:5173")
      assert_equal "http://[::1]:5173", FrontendUrl.origin!("http://[::1]:5173")
      assert_equal "https://enarm.test", FrontendUrl.origin!("https://enarm.test")

      non_loopback_http = [
        "http://enarm.test",
        "http://example.com:5173",
        "http://0.0.0.0:5173",
        "http://127.0.0.2:5173",
        "http://192.168.1.10:5173",
        "http://localhost.evil.com",
        "http://127.1",
        "http://[0:0:0:0:0:0:0:1]:5173"
      ]

      non_loopback_http.each do |bad_origin|
        assert_raises(FrontendUrl::InvalidOrigin, "Expected #{env_name} to reject #{bad_origin.inspect}") do
          FrontendUrl.origin!(bad_origin)
        end
      end
    end
  end

  test "requires HTTPS in production and rejects all HTTP origins including loopback" do
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))

    assert_equal "https://enarm.godieboy.com", FrontendUrl.origin!("https://enarm.godieboy.com/")
    assert_equal "https://enarm.test:8443", FrontendUrl.origin!("https://enarm.test:8443")
    assert_equal FrontendUrl::DEFAULT_ORIGIN, FrontendUrl.origin!("")

    http_origins = [
      "http://localhost",
      "http://localhost:5173",
      "http://127.0.0.1",
      "http://127.0.0.1:5173",
      "http://[::1]:5173",
      "http://enarm.godieboy.com"
    ]

    http_origins.each do |bad_origin|
      error = assert_raises(FrontendUrl::InvalidOrigin, "Expected production to reject #{bad_origin.inspect}") do
        FrontendUrl.origin!(bad_origin)
      end
      assert_equal FrontendUrl::INVALID_ORIGIN_MESSAGE, error.message
    end
  end

  test "rejects malformed origins and invalid host or port forms with a fixed diagnostic" do
    malformed_origins = [
      "https://enarm.test?foo=bar",
      "https://enarm.test?",
      "https://enarm.test#section",
      "https://enarm.test#",
      "https://user:pass@enarm.test",
      "https://user@enarm.test",
      "https://@enarm.test",
      "https://enarm.test/subpath",
      "https://enarm.test/subpath/",
      "//enarm.test",
      "ftp://enarm.test",
      "javascript:alert(1)",
      "not a url",
      "https://enarm.test:",
      "https://enarm.test:0",
      "https://enarm.test:65536",
      "https://enarm.test:99999",
      "https://enarm.test:0443",
      "https://enarm.test:-1",
      "https://enarm.test:abc",
      "http://[::1]:",
      "http://[::1]:0",
      "http://[::1]:65536",
      "https://:443",
      "https://.",
      "https://..",
      "https://.enarm.test",
      "https://enarm.test.",
      "https://enarm..test",
      "https://-enarm.test",
      "https://enarm-.test",
      "https://enarm_test.com",
      "https://999.999.999.999",
      "https://1.2.3.4.5",
      "http://0177.0.0.1",
      "https://[::1::2]",
      "https://#{"a" * 64}.com",
      "https://a#{".b" * 130}"
    ]

    malformed_origins.each do |bad_origin|
      error = assert_raises(FrontendUrl::InvalidOrigin, "Expected origin! to reject #{bad_origin.inspect}") do
        FrontendUrl.origin!(bad_origin)
      end
      assert_equal FrontendUrl::INVALID_ORIGIN_MESSAGE, error.message

      assert_raises(FrontendUrl::InvalidOrigin, "Expected origin to reject #{bad_origin.inspect}") do
        FrontendUrl.origin(bad_origin)
      end
    end
  end

  test "same_origin_url? allows valid same-origin URLs and rejects off-origin or malformed URLs" do
    assert FrontendUrl.same_origin_url?("https://enarm.test/dashboard?payment=success", "https://enarm.test")
    assert FrontendUrl.same_origin_url?("https://ENARM.TEST/dashboard?email=user@example.com", "https://enarm.test/")
    assert FrontendUrl.same_origin_url?("http://localhost:5173/checkout", "http://localhost:5173")

    invalid_urls = [
      nil,
      "",
      "   ",
      " https://enarm.test/dashboard",
      "https://enarm.test/dashboard ",
      "https://example.invalid/dashboard",
      "http://enarm.test/dashboard",
      "https://enarm.test:8443/dashboard",
      "https://enarm.test:/dashboard",
      "https://enarm.test:0443/dashboard",
      "https://enarm.test:65536/dashboard",
      "https://user@enarm.test/dashboard",
      "https://@enarm.test/dashboard",
      "https://enarm.test@example.invalid/dashboard",
      "/dashboard",
      "//enarm.test/dashboard",
      "javascript:alert(1)"
    ]

    invalid_urls.each do |bad_url|
      refute FrontendUrl.same_origin_url?(bad_url, "https://enarm.test"),
        "Expected same_origin_url? to reject #{bad_url.inspect}"
    end

    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))
    refute FrontendUrl.same_origin_url?("http://localhost:5173/checkout", "http://localhost:5173")
  end

  test "reset_password_url builds fragment token link using the shared strict origin policy" do
    assert_equal "https://enarm.test/reset-password#token=abc%2B123",
      FrontendUrl.reset_password_url("abc+123", "https://enarm.test///")
    assert_equal "#{FrontendUrl::DEFAULT_ORIGIN}/reset-password#token=abc",
      FrontendUrl.reset_password_url("abc", "")

    assert_raises(FrontendUrl::InvalidOrigin) do
      FrontendUrl.reset_password_url("abc", "https://@enarm.test")
    end
  end
end
