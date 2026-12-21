require "test_helper"

class FrontendUrlTest < ActiveSupport::TestCase
  test "origin! and origin normalize trailing slashes, whitespace, and default ports" do
    assert_equal "https://enarm.test", FrontendUrl.origin!("  https://enarm.test///  ")
    assert_equal "https://enarm.test", FrontendUrl.origin("  https://enarm.test///  ")
    assert_equal "https://enarm.test", FrontendUrl.origin!("https://enarm.test:443/")
    assert_equal "http://localhost:5173", FrontendUrl.origin!("http://localhost:5173///")
    assert_equal "http://localhost:5173", FrontendUrl.origin("http://localhost:5173///")
  end

  test "origin! and origin fall back to DEFAULT_ORIGIN when blank or nil" do
    [ nil, "", "   " ].each do |blank_value|
      assert_equal FrontendUrl::DEFAULT_ORIGIN, FrontendUrl.origin!(blank_value)
      assert_equal FrontendUrl::DEFAULT_ORIGIN, FrontendUrl.origin(blank_value)
    end
  end

  test "origin! raises and origin falls back consistently for malformed origins" do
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
      "not a url"
    ]

    malformed_origins.each do |bad_origin|
      assert_raises(FrontendUrl::InvalidOrigin, "Expected origin! to reject #{bad_origin.inspect}") do
        FrontendUrl.origin!(bad_origin)
      end

      assert_equal FrontendUrl::DEFAULT_ORIGIN, FrontendUrl.origin(bad_origin),
        "Expected origin to fall back to DEFAULT_ORIGIN for #{bad_origin.inspect}"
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
  end

  test "reset_password_url builds fragment token link using the shared origin policy" do
    assert_equal "https://enarm.test/reset-password#token=abc%2B123",
      FrontendUrl.reset_password_url("abc+123", "https://enarm.test///")
    assert_equal "#{FrontendUrl::DEFAULT_ORIGIN}/reset-password#token=abc",
      FrontendUrl.reset_password_url("abc", "https://@enarm.test")
  end
end
