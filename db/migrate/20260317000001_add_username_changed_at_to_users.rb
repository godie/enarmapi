class AddUsernameChangedAtToUsers < ActiveRecord::Migration[8.1]
  def change
    # Nullable: las filas existentes no han cambiado su username, asi que el
    # primer cambio es libre. Reversible con rails db:rollback.
    add_column :users, :username_changed_at, :datetime
  end
end
