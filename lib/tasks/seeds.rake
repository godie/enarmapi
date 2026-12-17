namespace :db do
  namespace :seed do
    desc "Carga la lista fija de especialidades medicas (idempotente; renombra categorias legadas)"
    task specialties: :environment do
      load Rails.root.join("db/seeds/specialties.rb")
      puts "Especialidades cargadas (#{Category.count} categorias en total)."
    end
  end
end
