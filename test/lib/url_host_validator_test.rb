# frozen_string_literal: true

require "test_helper"

class UrlHostValidatorTest < ActiveSupport::TestCase
  SyntheticUri = Struct.new(:scheme, :host, :port, :default_port)

  test "valid_host? accepts valid hostnames, IPv4 addresses, and bracketed IPv6 literals" do
    [
      "localhost",
      "enarm.godieboy.com",
      "API-1.staging.godieboy.com",
      "#{"a" * 63}.example.com",
      "127.0.0.1",
      "0.0.0.0",
      "255.255.255.255",
      "[::1]",
      "[2001:db8::1]",
      "[::ffff:192.0.2.1]"
    ].each do |host|
      assert UrlHostValidator.valid_host?(host), "Expected valid_host? to accept #{host.inspect}"
    end
  end

  test "valid_host? rejects invalid hostnames, IPv4 forms, and malformed IPv6 literals" do
    [
      nil,
      "",
      ".",
      "..",
      ".enarm.test",
      "enarm.test.",
      "enarm..test",
      "-enarm.test",
      "enarm-.test",
      "enarm_test.com",
      "999.999.999.999",
      "1.2.3.4.5",
      "0177.0.0.1",
      "example.123",
      "#{"a" * 64}.com",
      "a#{".b" * 130}",
      "::1",
      "[::1",
      "::1]",
      "[::1::2]",
      "[fe80::1%eth0]",
      "[127.0.0.1]"
    ].each do |host|
      refute UrlHostValidator.valid_host?(host), "Expected valid_host? to reject #{host.inspect}"
    end
  end

  test "valid_ipv6_literal? validates bracketed IPv6 addresses without zone IDs" do
    assert UrlHostValidator.valid_ipv6_literal?("[::1]")
    assert UrlHostValidator.valid_ipv6_literal?("[2001:db8:85a3::8a2e:370:7334]")

    [ nil, "", "::1", "[::1", "::1]", "[::1::2]", "[fe80::1%eth0]", "[127.0.0.1]", "[not-ipv6]" ].each do |value|
      refute UrlHostValidator.valid_ipv6_literal?(value), "Expected valid_ipv6_literal? to reject #{value.inspect}"
    end
  end

  test "extract_authority strips scheme, path, query, and fragment" do
    assert_equal "enarm.test", UrlHostValidator.extract_authority("https://enarm.test/path?foo=bar#frag")
    assert_equal "ENARM.TEST:8443", UrlHostValidator.extract_authority("HTTPS://ENARM.TEST:8443?foo=bar")
    assert_equal "[::1]:5173", UrlHostValidator.extract_authority("http://[::1]:5173/dashboard#top")
    assert_equal "", UrlHostValidator.extract_authority("")
    assert_equal "", UrlHostValidator.extract_authority(nil)
  end

  test "split_host_and_port splits hostnames, IPv6 literals, and rejects unmatched IPv6 brackets" do
    assert_equal [ "enarm.test", nil ], UrlHostValidator.split_host_and_port("enarm.test")
    assert_equal [ "enarm.test", "8443" ], UrlHostValidator.split_host_and_port("enarm.test:8443")
    assert_equal [ "enarm.test", "" ], UrlHostValidator.split_host_and_port("enarm.test:")
    assert_equal [ "[::1]", nil ], UrlHostValidator.split_host_and_port("[::1]")
    assert_equal [ "[::1]", "5173" ], UrlHostValidator.split_host_and_port("[::1]:5173")
    assert_equal [ "[::1]", "" ], UrlHostValidator.split_host_and_port("[::1]:")
    assert_equal [ nil, nil ], UrlHostValidator.split_host_and_port("[::1")
    assert_equal [ nil, nil ], UrlHostValidator.split_host_and_port("[::1]extra:5173")
    assert_equal [ nil, nil ], UrlHostValidator.split_host_and_port("")
    assert_equal [ nil, nil ], UrlHostValidator.split_host_and_port(nil)
  end

  test "valid_port_string? accepts 1..65535 without leading zeros and rejects invalid ports" do
    %w[1 80 443 3000 65535].each do |port|
      assert UrlHostValidator.valid_port_string?(port), "Expected valid_port_string? to accept #{port.inspect}"
    end

    [ nil, "", "0", "080", "0443", "65536", "99999", "-1", "abc", 443 ].each do |port|
      refute UrlHostValidator.valid_port_string?(port), "Expected valid_port_string? to reject #{port.inspect}"
    end
  end

  test "valid_authority_port? validates ports and rejects unmatched IPv6 brackets" do
    assert UrlHostValidator.valid_authority_port?("https://enarm.test", URI.parse("https://enarm.test"))
    assert UrlHostValidator.valid_authority_port?("https://enarm.test:8443/path", URI.parse("https://enarm.test:8443/path"))
    assert UrlHostValidator.valid_authority_port?("http://[::1]", URI.parse("http://[::1]"))
    assert UrlHostValidator.valid_authority_port?("http://[::1]:5173/app", URI.parse("http://[::1]:5173/app"))

    refute UrlHostValidator.valid_authority_port?("https://enarm.test:", URI.parse("https://enarm.test:"))
    refute UrlHostValidator.valid_authority_port?("https://enarm.test:0443", URI.parse("https://enarm.test:0443"))
    refute UrlHostValidator.valid_authority_port?("https://enarm.test:65536", URI.parse("https://enarm.test:65536"))
    refute UrlHostValidator.valid_authority_port?("http://[::1]:", URI.parse("http://[::1]:"))
    refute UrlHostValidator.valid_authority_port?("https://:443", SyntheticUri.new("https", "", 443, 443))

    # Unmatched IPv6 bracket must be rejected even when uri.port is valid
    unmatched_uri = SyntheticUri.new("http", "[::1", 80, 80)
    refute UrlHostValidator.valid_authority_port?("http://[::1", unmatched_uri)
    refute UrlHostValidator.valid_authority_port?("http://[::1]extra:80", unmatched_uri)
  end

  test "format_origin lowercases host and omits default ports" do
    assert_equal "https://enarm.test", UrlHostValidator.format_origin(URI.parse("https://ENARM.TEST:443/"))
    assert_equal "https://enarm.test:8443", UrlHostValidator.format_origin(URI.parse("https://ENARM.TEST:8443/"))
    assert_equal "http://localhost", UrlHostValidator.format_origin(URI.parse("http://LOCALHOST:80"))
    assert_equal "http://[::1]:5173", UrlHostValidator.format_origin(URI.parse("http://[::1]:5173/"))
  end

  test "development_or_test? reflects Rails.env" do
    %w[development test].each do |env_name|
      Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new(env_name))
      assert UrlHostValidator.development_or_test?
    end

    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))
    refute UrlHostValidator.development_or_test?
  end
end
