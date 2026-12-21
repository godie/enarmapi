class AddKeySuggestionsToAnswersAndQuestions < ActiveRecord::Migration[8.1]
  def change
    add_column :answers, :suggested_correct, :boolean, default: false, null: false
    add_column :questions, :key_suggestion_justification, :text
  end
end
