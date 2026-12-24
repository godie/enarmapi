class AddStripeDiscountFieldsToCoupons < ActiveRecord::Migration[8.1]
  def up
    change_table :coupons, bulk: true do |t|
      t.string :stripe_promotion_code_id
      t.string :stripe_coupon_id
      t.decimal :percent_off, precision: 5, scale: 2
      t.integer :amount_off_cents
    end

    change_table :user_coupons, bulk: true do |t|
      t.datetime :reserved_at
      t.string :reservation_token
    end

    # Conserva la asignacion usada mas antigua cuando existan duplicados, antes
    # de imponer unicidad por (user_id, coupon_id).
    execute <<~SQL
      DELETE uc FROM user_coupons uc
      LEFT JOIN (
        SELECT COALESCE(MIN(CASE WHEN used_at IS NOT NULL THEN id END), MIN(id)) AS keep_id,
               user_id, coupon_id
        FROM user_coupons
        GROUP BY user_id, coupon_id
      ) keep ON keep.keep_id = uc.id
      WHERE keep.keep_id IS NULL
    SQL

    add_index :user_coupons, [ :user_id, :coupon_id ],
              unique: true, name: "index_user_coupons_on_user_and_coupon_unique"
  end

  def down
    remove_index :user_coupons, name: "index_user_coupons_on_user_and_coupon_unique"
    change_table :user_coupons, bulk: true do |t|
      t.remove :reserved_at, :reservation_token
    end
    change_table :coupons, bulk: true do |t|
      t.remove :stripe_promotion_code_id, :stripe_coupon_id, :percent_off, :amount_off_cents
    end
  end
end
