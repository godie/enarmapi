namespace :clinical_cases do
  desc "Importa el CSV revisado de enarmapi#218. Dry-run por defecto; DRY_RUN=0 escribe."
  task import_csv: :environment do
    path = ENV["CSV_PATH"]
    abort "Uso: CSV_PATH=/ruta/al/archivo.csv bin/rails clinical_cases:import_csv" if path.blank?

    dry_run = ENV.fetch("DRY_RUN", "1") != "0"
    if !dry_run && Rails.env.production? && ENV["CONFIRM_PROD"] != "YES"
      abort "Produccion requiere CONFIRM_PROD=YES para escribir (dry-run por defecto)"
    end

    importer = ClinicalCaseCsvImporter.new(
      path, update_existing: ENV.fetch("UPDATE_EXISTING", "0") == "1"
    )

    if dry_run
      result = importer.dry_run
      unless result[:ok]
        puts "CSV invalido (#{result[:errors].size} problemas):"
        result[:errors].each { |error| puts "  - #{error}" }
        abort "Dry-run fallo: no se escribio nada"
      end
      puts "Dry-run: #{result[:cases]} casos, #{result[:questions]} preguntas; " \
           "crear #{result[:create_cases]} casos / #{result[:create_questions]} preguntas, " \
           "actualizar #{result[:update_cases]} casos / #{result[:update_questions]} preguntas. " \
           "Sin escrituras."
    else
      result = importer.import!
      puts "Importado: #{result[:created_cases]} casos creados, #{result[:updated_cases]} actualizados, " \
           "#{result[:created_questions]} preguntas creadas, #{result[:updated_questions]} actualizadas, " \
           "#{result[:skipped_questions]} omitidas."
    end
  rescue ArgumentError, ActiveRecord::RecordInvalid => e
    # Sin contenido de celdas ni stack trace: solo un mensaje generico.
    abort "No se pudo importar el CSV: #{e.class}"
  end
end
