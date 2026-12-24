class CreateSpecialistInvitationsAndApplications < ActiveRecord::Migration[8.1]
  def change
    create_table :specialist_invitations do |t|
      t.string :token_digest, null: false
      t.datetime :expires_at, null: false
      t.datetime :used_at
      t.bigint :created_by_id, null: false
      t.timestamps
    end
    add_index :specialist_invitations, :token_digest, unique: true
    add_index :specialist_invitations, [ :created_by_id, :created_at ]

    create_table :specialist_applications do |t|
      t.bigint :user_id, null: false
      t.bigint :invitation_id
      t.integer :status, null: false, default: 0
      t.text :rejection_reason
      t.bigint :reviewed_by_id
      t.datetime :reviewed_at
      t.text :ciphertext_cedula, null: false
      t.virtual :pending_user_id, type: :integer,
                as: "IF(status = 0, user_id, NULL)", stored: true
      t.timestamps
    end
    add_index :specialist_applications, :pending_user_id, unique: true
    add_index :specialist_applications, :user_id
    add_index :specialist_applications, :invitation_id
    add_index :specialist_applications, :status
  end
end
