class AddProgressFieldsToUserExams < ActiveRecord::Migration[8.1]
  def change
    add_column :user_exams, :draft_answers, :json
    add_column :user_exams, :flagged_question_ids, :json
    add_column :user_exams, :current_question_index, :integer, default: 0, null: false
    add_column :user_exams, :elapsed_seconds, :integer, default: 0, null: false
  end
end
