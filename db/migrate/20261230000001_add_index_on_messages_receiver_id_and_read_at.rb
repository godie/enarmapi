class AddIndexOnMessagesReceiverIdAndReadAt < ActiveRecord::Migration[8.1]
  # Indice compuesto sobre messages(receiver_id, read_at) para consultas rapidas de resumen de no leidos.
  def change
    add_index :messages, [ :receiver_id, :read_at ]
  end
end
