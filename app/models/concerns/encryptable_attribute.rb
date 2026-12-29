# frozen_string_literal: true

# Cifra atributos sensibles en reposo con ActiveSupport::MessageEncryptor
# usando una clave derivada de secret_key_base y un salt por atributo.
module EncryptableAttribute
  extend ActiveSupport::Concern

  class_methods do
    def encryptable_attribute(attribute, salt:, column: attribute)
      raise ArgumentError, "salt is required" if salt.to_s.strip.empty?

      column_name = column.to_sym
      salt_value = salt.to_s.freeze

      define_method(attribute) do
        ciphertext = self[column_name]
        return nil if ciphertext.blank?

        EncryptableAttribute.encryptor_for(salt_value).decrypt_and_verify(ciphertext)
      rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveSupport::MessageVerifier::InvalidSignature
        nil
      end

      define_method(:"#{attribute}=") do |value|
        plain = value.to_s.strip
        self[column_name] = plain.present? ? EncryptableAttribute.encryptor_for(salt_value).encrypt_and_sign(plain) : nil
      end
    end
  end

  def self.encryptor_for(salt)
    ActiveSupport::MessageEncryptor.new(Rails.application.key_generator.generate_key(salt, 32))
  end
end
