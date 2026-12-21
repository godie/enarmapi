namespace :migrations do
  desc "Verifica que no haya migraciones pendientes (salida neutra, sin detalles internos)."
  task check_pending: :environment do
    ActiveRecord::Migration.check_all_pending!
    puts "Migraciones al dia"
  rescue ActiveRecord::PendingMigrationError
    abort "Hay migraciones pendientes"
  end
end
