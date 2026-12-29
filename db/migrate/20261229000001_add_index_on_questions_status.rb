class AddIndexOnQuestionsStatus < ActiveRecord::Migration[8.1]
  # Indice sobre questions.status para evitar escaneos completos en Question.visible_to_players.
  def change
    add_index :questions, :status
  end
end
