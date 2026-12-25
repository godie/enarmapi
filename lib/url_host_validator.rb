# frozen_string_literal: true

require "ipaddr"
require "uri"

# Validadores compartidos de host, direcciones IP, puertos y formato de origen.
#
# Depende solo de la biblioteca estandar de Ruby para poder cargarse con
# require_relative antes de que el autoloader de Rails (Zeitwerk) arranque
# (por ejemplo desde config/host_allowlist.rb en config/environments/production.rb)
# y tambien autoload/eager-load normalmente desde lib/.
module UrlHostValidator
  IPV4_REGEX = /\A(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\z/
  HOSTNAME_LABEL_REGEX = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/i

  class << self
    def valid_host?(host)
      return false unless host.is_a?(String) && !host.empty?
      return true if IPV4_REGEX.match?(host)
      return valid_ipv6_literal?(host) if host.start_with?("[") || host.end_with?("]")
      return false if host.length > 253

      labels = host.split(".", -1)
      return false if labels.empty? || labels.any? { |label| !HOSTNAME_LABEL_REGEX.match?(label) }

      !labels.last.match?(/\A\d+\z/)
    end

    def valid_ipv6_literal?(host)
      return false unless host.is_a?(String) && host.start_with?("[") && host.end_with?("]") && !host.include?("%")

      IPAddr.new(host[1..-2]).ipv6?
    rescue IPAddr::InvalidAddressError
      false
    end

    def extract_authority(url)
      url.to_s.sub(%r{\Ahttps?://}i, "").split(%r{[/?#]}, 2).first.to_s
    end

    def split_host_and_port(candidate)
      return [ nil, nil ] unless candidate.is_a?(String) && !candidate.empty?

      if candidate.start_with?("[")
        match = candidate.match(/\A(\[[^\]]+\])(?::(.*))?\z/)
        return [ nil, nil ] unless match

        [ match[1], match[2] ]
      elsif candidate.include?(":")
        parts = candidate.split(":", 2)
        [ parts[0], parts[1] ]
      else
        [ candidate, nil ]
      end
    end

    def valid_port_string?(port)
      port.is_a?(String) && port.match?(/\A[1-9]\d*\z/) && port.to_i.between?(1, 65535)
    end

    def valid_authority_port?(url, uri)
      return false unless uri.port.is_a?(Integer) && uri.port.between?(1, 65535)

      host, port_part = split_host_and_port(extract_authority(url))
      return false if host.nil? || host.empty?
      return true if port_part.nil?

      valid_port_string?(port_part)
    end

    def format_origin(uri)
      port_suffix = uri.port && uri.port != uri.default_port ? ":#{uri.port}" : ""
      "#{uri.scheme}://#{uri.host.downcase}#{port_suffix}"
    end

    def development_or_test?
      return false unless defined?(Rails) && Rails.respond_to?(:env)

      Rails.env.development? || Rails.env.test?
    end
  end
end
