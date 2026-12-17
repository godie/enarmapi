class AddModerationFieldsToClinicalCases < ActiveRecord::Migration[8.1]
  def change
    add_column :clinical_cases, :moderation_notes, :text
    add_column :clinical_cases, :rejection_reason, :text
  end
end
