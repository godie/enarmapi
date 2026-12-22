class CreateAiSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_settings do |t|
      t.integer :singleton, null: false, default: 1
      t.string :provider
      t.string :base_url
      t.string :model
      t.text :api_key # cifrado con MessageEncryptor derivado de secret_key_base
      t.bigint :updated_by_id
      t.text :last_changed_fields # JSON con nombres de campos, nunca valores
      t.timestamps
    end
    add_index :ai_settings, :singleton, unique: true
  end
end
