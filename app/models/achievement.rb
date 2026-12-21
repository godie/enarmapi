class Achievement < ApplicationRecord
  ALLOWED_ICON_TYPES = %w[image/png image/jpeg].freeze
  MAX_ICON_SIZE = 1.megabyte

  has_one_attached :icon
  has_many :user_achievements, dependent: :destroy
  has_many :users, through: :user_achievements

  validates :name, presence: true, uniqueness: true
  validates :description, presence: true
  validates :criteria, presence: true
end
