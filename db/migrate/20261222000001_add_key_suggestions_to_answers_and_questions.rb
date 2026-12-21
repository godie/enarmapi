class AddKeySuggestionsToAnswersAndQuestions < ActiveRecord::Migration[8.1]
  def change
    add_column :answers, :suggested_correct, :boolean, default: false, null: false
    add_column :questions, :key_suggestion_justification, :text
    # Procedencia fiable del flujo de confirmacion humana (importador PDF y,
    # mas adelante, el CSV de #218). No se infiere de las sugerencias.
    add_column :questions, :key_confirmation_required, :boolean, default: false, null: false
  end
end
