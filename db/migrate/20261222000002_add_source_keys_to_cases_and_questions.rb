class AddSourceKeysToCasesAndQuestions < ActiveRecord::Migration[8.1]
  def change
    add_column :clinical_cases, :source_case_number, :integer
    add_index :clinical_cases, :source_case_number, unique: true

    add_column :questions, :source_question_number, :integer
    add_index :questions, [ :clinical_case_id, :source_question_number ], unique: true
  end
end
