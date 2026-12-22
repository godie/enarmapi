require "test_helper"

class ApiUrlTest < ActiveSupport::TestCase
  test "origin! and origin normalize trailing slashes, whitespace, host case, and default ports" do
    assert_equal "https://enarmapi.godieboy.com", ApiUrl.origin!("  https://ENARMAPI.GODIEBOY.COM///  ")
    assert_equal "https://enarmapi.godieboy.com", ApiUrl.origin("  https://ENARMAPI.GODIEBOY.COM///  ")
    assert_equal "https://enarmapi.godieboy.com", ApiUrl.origin!("https://enarmapi.godieboy.com:443/")
    assert_equal "https://enarmapi.godieboy.com:8443", ApiUrl.origin!("https://enarmapi.godieboy.com:8443/")
    assert_equal "http://localhost:3000", ApiUrl.origin!("http://LOCALHOST:3000///")
    assert_equal "http://localhost", ApiUrl.origin!("http://localhost:80/")
    assert_equal "http://127.0.0.1:3000", ApiUrl.origin!("http://127.0.0.1:3000/")
    assert_equal "http://[::1]:3000", ApiUrl.origin!("http://[::1]:3000/")
  end

  test "origin! defaults to localhost:3000 in development and test when blank or nil" do
    %w[development test].each do |env_name|
      Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new(env_name))

      [ nil, "", "   " ].each do |blank_value|
        assert_equal ApiUrl::DEFAULT_LOCAL_ORIGIN, ApiUrl.origin!(blank_value)
        assert_equal ApiUrl::DEFAULT_LOCAL_ORIGIN, ApiUrl.origin(blank_value)
      end
    end
  end

  test "origin! defaults to production API origin in production when blank or nil" do
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))

    [ nil, "", "   " ].each do |blank_value|
      assert_equal ApiUrl::DEFAULT_ORIGIN, ApiUrl.origin!(blank_value)
      assert_equal ApiUrl::DEFAULT_ORIGIN, ApiUrl.origin(blank_value)
    end
  end

  test "allows loopback HTTP in development and test but rejects non-loopback HTTP" do
    %w[development test].each do |env_name|
      Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new(env_name))

      assert_equal "http://localhost", ApiUrl.origin!("http://localhost")
      assert_equal "http://localhost:3000", ApiUrl.origin!("http://localhost:3000")
      assert_equal "http://127.0.0.1:3000", ApiUrl.origin!("http://127.0.0.1:3000")
      assert_equal "http://[::1]:3000", ApiUrl.origin!("http://[::1]:3000")

      [
        "http://enarmapi.godieboy.com",
        "http://example.com:3000",
        "http://0.0.0.0:3000",
        "http://127.0.0.2:3000",
        "http://localhost.evil.com"
      ].each do |bad_origin|
        assert_raises(ApiUrl::InvalidOrigin, "Expected #{env_name} to reject #{bad_origin.inspect}") do
          ApiUrl.origin!(bad_origin)
        end
      end
    end
  end

  test "requires HTTPS in production and rejects all HTTP origins including loopback" do
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))

    assert_equal "https://enarmapi.godieboy.com", ApiUrl.origin!("https://enarmapi.godieboy.com/")
    assert_equal "https://api.enarm.test:8443", ApiUrl.origin!("https://api.enarm.test:8443")

    [
      "http://localhost",
      "http://localhost:3000",
      "http://127.0.0.1:3000",
      "http://[::1]:3000",
      "http://enarmapi.godieboy.com"
    ].each do |bad_origin|
      error = assert_raises(ApiUrl::InvalidOrigin, "Expected production to reject #{bad_origin.inspect}") do
        ApiUrl.origin!(bad_origin)
      end
      assert_equal ApiUrl::INVALID_ORIGIN_MESSAGE, error.message
    end
  end

  test "rejects malformed origins with a fixed diagnostic" do
    [
      "https://enarmapi.godieboy.com?foo=bar",
      "https://enarmapi.godieboy.com#frag",
      "https://user:pass@enarmapi.godieboy.com",
      "https://enarmapi.godieboy.com/v2",
      "//enarmapi.godieboy.com",
      "ftp://enarmapi.godieboy.com",
      "javascript:alert(1)",
      "https://enarmapi.godieboy.com:0",
      "https://enarmapi.godieboy.com:65536",
      "https://enarmapi.godieboy.com:0443",
      "https://enarmapi_bad.com"
    ].each do |bad_origin|
      error = assert_raises(ApiUrl::InvalidOrigin, "Expected origin! to reject #{bad_origin.inspect}") do
        ApiUrl.origin!(bad_origin)
      end
      assert_equal ApiUrl::INVALID_ORIGIN_MESSAGE, error.message
    end
  end

  test "url_options returns protocol, lowercase host, and non-default port" do
    assert_equal(
      { protocol: "https", host: "enarmapi.godieboy.com", port: nil },
      ApiUrl.url_options("https://ENARMAPI.GODIEBOY.COM:443/")
    )
    assert_equal(
      { protocol: "https", host: "enarmapi.godieboy.com", port: 8443 },
      ApiUrl.url_options("https://enarmapi.godieboy.com:8443")
    )
    assert_equal(
      { protocol: "http", host: "localhost", port: 3000 },
      ApiUrl.url_options("http://localhost:3000")
    )
    assert_equal(
      { protocol: "http", host: "localhost", port: nil },
      ApiUrl.url_options("http://localhost:80")
    )
  end
end
