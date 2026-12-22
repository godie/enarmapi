class EnforceUniqueUserAchievementsAndBackfillCompletedUserExams < ActiveRecord::Migration[8.1]
  # Esta migracion NO borra filas ni reescribe datos: verifica que no haya
  # duplicados y agrega el indice unico. Si existen duplicados, aborta con un
  # conteo para que el operador los consolide manualmente antes de reintentar.
  # El backfill de user_exams se elimino porque UserExamsController#update
  # escribe status='completed' y completed_at juntos y UnlockService ya cuenta
  # solo intentos completados: no hay filas que requieran reparacion.
  # down quita solo el indice; no revierte cambios de datos (no los hace).
  def up
    duplicate = select_value(<<~SQL)
      SELECT COUNT(*) FROM (
        SELECT user_id, achievement_id
        FROM user_achievements
        GROUP BY user_id, achievement_id
        HAVING COUNT(*) > 1
        LIMIT 1
      ) duplicates
    SQL

    if duplicate.to_i.positive?
      raise ActiveRecord::IrreversibleMigration,
            "Existen grupos duplicados en user_achievements; consolidarlos manualmente antes de migrar"
    end

    unless index_exists?(:user_achievements, [ :user_id, :achievement_id ], unique: true)
      add_index :user_achievements, [ :user_id, :achievement_id ], unique: true
    end
  end

  def down
    if index_exists?(:user_achievements, [ :user_id, :achievement_id ], unique: true)
      remove_index :user_achievements, [ :user_id, :achievement_id ]
    end
  end
end
