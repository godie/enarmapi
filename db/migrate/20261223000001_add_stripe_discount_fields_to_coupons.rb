class AddStripeDiscountFieldsToCoupons < ActiveRecord::Migration[8.1]
  def change
    change_table :coupons, bulk: true do |t|
      t.string :stripe_promotion_code_id
      t.string :stripe_coupon_id
      t.decimal :percent_off, precision: 5, scale: 2
      t.integer :amount_off_cents
    end
  end
end
