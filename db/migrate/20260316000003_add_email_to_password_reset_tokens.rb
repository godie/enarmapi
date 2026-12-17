class AddEmailToPasswordResetTokens < ActiveRecord::Migration[8.1]
  def change
    add_column :password_reset_tokens, :email, :string
  end
end
