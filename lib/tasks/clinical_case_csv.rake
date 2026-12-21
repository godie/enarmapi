namespace :clinical_cases do
  desc "Importa el CSV revisado de enarmapi#218. dry-run por defecto; pasa DRY_RUN=0 para escribir."
  task import_csv: :environment do
    path = ENV["CSV_PATH"]
    abort "Uso: CSV_PATH=/ruta/al/archivo.csv bin/rails clinical_cases:import_csv" if path.blank?

    importer = ClinicalCaseCsvImporter.new(path)
    dry_run = ENV.fetch("DRY_RUN", "1") != "0"

    if dry_run
      result = importer.dry_run
      if result[:ok]
        puts "Dry-run: #{result[:cases]} casos, #{result[:questions]} preguntas; " \
             "crear #{result[:create_cases]} casos / #{result[:create_questions]} preguntas, " \
             "actualizar #{result[:update_cases]} casos / #{result[:update_questions]} preguntas. " \
             "Sin escrituras."
      else
        puts "CSV invalido (#{result[:errors].size} problemas):"
        result[:errors].each { |error| puts "  - #{error}" }
      end
    else
      result = importer.import!
      puts "Importado: #{result[:created_cases]} casos creados, #{result[:updated_cases]} actualizados, " \
           "#{result[:created_questions]} preguntas creadas, #{result[:updated_questions]} actualizadas."
    end
  rescue ArgumentError => e
    abort e.message
  end
end
