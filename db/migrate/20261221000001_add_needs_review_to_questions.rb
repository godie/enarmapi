class AddNeedsReviewToQuestions < ActiveRecord::Migration[8.1]
  def change
    add_column :questions, :needs_review, :boolean, default: false, null: false
  end
end
