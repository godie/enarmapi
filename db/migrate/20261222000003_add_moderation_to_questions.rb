class AddModerationToQuestions < ActiveRecord::Migration[8.1]
  def change
    add_column :questions, :status, :integer, default: 1, null: false
    add_column :questions, :user_id, :bigint
    add_column :questions, :rejection_reason, :text
    add_index :questions, :user_id
  end
end
