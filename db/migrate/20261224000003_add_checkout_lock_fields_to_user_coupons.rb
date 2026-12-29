class AddCheckoutLockFieldsToUserCoupons < ActiveRecord::Migration[8.1]
  def change
    change_table :user_coupons, bulk: true do |t|
      t.string :stripe_checkout_session_id
      t.datetime :payment_pending_at
      t.text :checkout_params
    end
  end
end
