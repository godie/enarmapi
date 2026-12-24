# frozen_string_literal: true

class SpecialistInvitation < ApplicationRecord
  belongs_to :created_by, class_name: "User"

  validates :token_digest, presence: true, uniqueness: true
  validates :expires_at, presence: true

  scope :unused, -> { where(used_at: nil) }
  scope :active, -> { unused.where("expires_at > ?", Time.current) }

  def used?
    used_at.present?
  end

  def expired?
    expires_at <= Time.current
  end
end
