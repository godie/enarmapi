class Coupon < ApplicationRecord
  has_many :user_coupons, dependent: :destroy
  has_many :users, through: :user_coupons

  validates :code, presence: true, uniqueness: true
  validates :coupon_type, presence: true
  validates :expiration_date, presence: true
  validates :percent_off, numericality: { greater_than: 0, less_than_or_equal_to: 100 }, allow_nil: true
  validates :amount_off_cents, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validate :local_discount_when_redeemable

  def self.find_by_normalized_code(code)
    normalized = code.to_s.strip
    return nil if normalized.blank?

    where("LOWER(code) = ?", normalized.downcase).first
  end

  def expired?
    expiration_date < Time.current
  end

  def stripe_discount_param
    if stripe_promotion_code_id.present?
      { promotion_code: stripe_promotion_code_id }
    elsif stripe_coupon_id.present?
      { coupon: stripe_coupon_id }
    end
  end

  def stripe_redeemable?
    stripe_discount_param.present?
  end

  def discount_amount_cents_for(subtotal_cents)
    subtotal = subtotal_cents.to_i
    return 0 if subtotal <= 0

    if percent_off.present?
      (subtotal * percent_off.to_d / 100).round.to_i.clamp(0, subtotal)
    elsif amount_off_cents.present?
      amount_off_cents.to_i.clamp(0, subtotal)
    else
      0
    end
  end

  private

  # Un cupón mapeado a Stripe sin descuento local no puede mostrar una vista
  # previa coherente con las condiciones cobradas por el proveedor.
  def local_discount_when_redeemable
    return unless stripe_redeemable?
    return if percent_off.present? || amount_off_cents.present?

    errors.add(:base, "un cupón habilitado para pagos requiere un descuento local")
  end
end
