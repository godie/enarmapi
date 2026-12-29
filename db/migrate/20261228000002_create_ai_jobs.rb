class CreateAiJobs < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_jobs do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false
      t.string :status, null: false, default: "queued"
      t.json :input_payload
      t.string :idempotency_key
      t.json :result_payload
      t.string :error_message
      t.integer :error_status
      t.datetime :started_at
      t.datetime :completed_at
      t.timestamps
    end

    add_index :ai_jobs, [ :user_id, :created_at ]
    add_index :ai_jobs, [ :status, :updated_at ]
    add_index :ai_jobs, [ :user_id, :idempotency_key ], unique: true
  end
end
