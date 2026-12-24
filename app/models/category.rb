# app/models/category.rb
class Category < ApplicationRecord
  # Asociaciones
  has_many :clinical_cases, dependent: :destroy
  has_many :questions, through: :clinical_cases

  # Validaciones
  validates :name, presence: true
  validates :name, uniqueness: { case_sensitive: false }

  # Callbacks
  before_save :normalize_name

  private

  # Solo espacios: titleize cambiaba mayusculas de nombres canonicos y
  # marcadores ("Medicina de Urgencias", "E2E T5"). Ver enarmapi#209.
  def normalize_name
    self.name = name.strip.gsub(/\s+/, " ") if name.present?
  end
end
