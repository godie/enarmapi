class AddRejectionReasonToFlashcards < ActiveRecord::Migration[8.1]
  def change
    add_column :flashcards, :rejection_reason, :text
  end
end
