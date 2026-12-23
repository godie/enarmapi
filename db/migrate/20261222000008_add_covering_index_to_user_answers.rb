class AddCoveringIndexToUserAnswers < ActiveRecord::Migration[8.1]
  # Indice cubrente para el agregado del ranking: WHERE is_correct = TRUE
  # GROUP BY user_id, COUNT(DISTINCT question_id) sin leer filas de la tabla.
  def change
    add_index :user_answers, [ :is_correct, :user_id, :question_id ],
              name: "index_user_answers_on_correct_user_question"
  end
end
