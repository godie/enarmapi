# frozen_string_literal: true

require "ipaddr"
require "uri"

# Resuelve y valida la lista de hosts permitidos (config.hosts) en produccion
# a partir de ALLOWED_HOSTS (lista separada por comas) o del host de API_URL,
# con respaldo seguro en DEFAULT_HOSTS para evitar que config.hosts quede vacio
# (lo que desactivaria HostAuthorization en Rails).
#
# Se carga con require_relative desde config/environments/production.rb porque
# ese archivo corre antes de que el autoloader de Rails este disponible.
module HostAllowlist
  DEFAULT_HOSTS = %w[enarmapi.godieboy.com enarmapi.onrender.com].freeze
  IPV4_REGEX = /\A(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\z/
  HOSTNAME_LABEL_REGEX = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/i

  class << self
    def for_env(env = ENV)
      resolution = resolve(env)
      resolution[:hosts]
    end

    # Aviso generico para el log en after_initialize cuando alguna variable
    # tiene entradas invalidas. Nunca incluye valores crudos.
    def warning(env = ENV)
      resolve(env)[:warning]
    end

    private

    def resolve(env)
      raw_allowed = env["ALLOWED_HOSTS"].to_s.strip
      unless raw_allowed.empty?
        return resolve_allowed_hosts(raw_allowed)
      end

      raw_api_url = env["API_URL"].to_s.strip
      unless raw_api_url.empty?
        return resolve_api_url_host(raw_api_url)
      end

      { hosts: DEFAULT_HOSTS, warning: nil }
    end

    def resolve_allowed_hosts(raw_allowed)
      valid = []
      had_invalid = false

      raw_allowed.split(",").each do |entry|
        candidate = entry.to_s.strip
        next if candidate.empty?

        normalized = normalize_host_entry(candidate)
        if normalized
          valid << normalized
        else
          had_invalid = true
        end
      end

      valid.uniq!
      if valid.empty?
        {
          hosts: DEFAULT_HOSTS,
          warning: "ALLOWED_HOSTS no contiene hosts validos; usando respaldo de hosts por defecto."
        }
      elsif had_invalid
        {
          hosts: valid,
          warning: "ALLOWED_HOSTS contiene entradas invalidas que fueron ignoradas."
        }
      else
        { hosts: valid, warning: nil }
      end
    end

    def resolve_api_url_host(raw_api_url)
      host = extract_https_origin_host(raw_api_url)
      if host
        { hosts: [ host ], warning: nil }
      else
        {
          hosts: DEFAULT_HOSTS,
          warning: "API_URL invalida para config.hosts; usando respaldo de hosts por defecto."
        }
      end
    end

    def extract_https_origin_host(value)
      return nil if value.include?("@")

      uri = URI.parse(value)
      return nil unless uri.is_a?(URI::HTTPS)
      return nil unless uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?
      return nil unless uri.path.empty? || uri.path.match?(%r{\A/+\z})
      return nil unless valid_host?(uri.host) && valid_authority_port?(value, uri)

      host = uri.host.downcase
      uri.port && uri.port != uri.default_port ? "#{host}:#{uri.port}" : host
    rescue URI::InvalidURIError
      nil
    end

    def normalize_host_entry(candidate)
      return nil if candidate.include?("://") || candidate.include?("/") ||
                    candidate.include?("?") || candidate.include?("#") ||
                    candidate.include?("@") || candidate.include?("*") ||
                    candidate.match?(/\s/)

      host, port = split_host_and_port(candidate)
      return nil unless valid_host?(host)

      if port.nil?
        host.downcase
      else
        return nil unless valid_port_string?(port)

        "#{host.downcase}:#{port}"
      end
    end

    def split_host_and_port(candidate)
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
      return false unless host.start_with?("[") && host.end_with?("]") && !host.include?("%")

      IPAddr.new(host[1..-2]).ipv6?
    rescue IPAddr::InvalidAddress
      false
    end

    def valid_port_string?(port)
      port.is_a?(String) && port.match?(/\A[1-9]\d*\z/) && port.to_i.between?(1, 65535)
    end

    def valid_authority_port?(url, uri)
      return false unless uri.port.is_a?(Integer) && uri.port.between?(1, 65535)

      authority = url.sub(%r{\Ahttps?://}i, "").split(%r{[/?#]}, 2).first.to_s
      _host, port_part = split_host_and_port(authority)
      return true if port_part.nil?

      valid_port_string?(port_part)
    end
  end
end
