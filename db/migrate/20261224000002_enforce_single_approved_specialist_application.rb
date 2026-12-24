class EnforceSingleApprovedSpecialistApplication < ActiveRecord::Migration[8.1]
  # Las tablas son nuevas y estan vacias en produccion: no se deduplica ni
  # reescribe historial. Si existieran duplicados, la creacion del indice
  # unico falla de forma explicita para resolverlos antes de continuar.
  def up
    add_column :specialist_applications, :approved_by_id, :bigint
    add_column :specialist_applications, :approved_at, :datetime
    add_index :specialist_applications, :approved_by_id

    execute <<~SQL
      UPDATE specialist_applications
      SET approved_by_id = reviewed_by_id, approved_at = reviewed_at
      WHERE status = 1
    SQL

    add_column :specialist_applications, :approved_user_id, :bigint,
               as: "IF(status = 1, user_id, NULL)", stored: true
    add_index :specialist_applications, :approved_user_id, unique: true

    # Alinea el tipo del indice generado previo con user_id (bigint).
    remove_index :specialist_applications, :pending_user_id
    remove_column :specialist_applications, :pending_user_id
    add_column :specialist_applications, :pending_user_id, :bigint,
               as: "IF(status = 0, user_id, NULL)", stored: true
    add_index :specialist_applications, :pending_user_id, unique: true
  end

  # Reversible en estructura; no reconstruye valores de columnas generadas ni
  # la auditoria de aprobacion backfillada.
  def down
    remove_index :specialist_applications, :pending_user_id
    remove_column :specialist_applications, :pending_user_id
    add_column :specialist_applications, :pending_user_id, :integer,
               as: "IF(status = 0, user_id, NULL)", stored: true
    add_index :specialist_applications, :pending_user_id, unique: true

    remove_index :specialist_applications, :approved_user_id
    remove_column :specialist_applications, :approved_user_id
    remove_index :specialist_applications, :approved_by_id
    remove_column :specialist_applications, :approved_by_id, :approved_at
  end
end
