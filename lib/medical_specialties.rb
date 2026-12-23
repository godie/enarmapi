# frozen_string_literal: true

# Lista fija de especialidades medicas (convocatoria ENARM 2026) mas las
# subespecialidades clasicas que el simulador usa como categoria.
#
# Las especialidades casi no cambian, asi que se siembran una vez con
# find_or_create_by! (idempotente) y no se tocan despues.
#
# Se carga con la tarea explicita `bin/rails db:seed:specialties` (NO con
# db/seeds.rb en produccion). Ver enarmapi#191.
#
# Nota: el modelo Category normaliza el nombre con titleize al guardar, asi
# que se busca con el mismo criterio para que el seed sea idempotente (el
# nombre guardado puede diferir del de la lista: "Medicina de Urgencias" ->
# "Medicina De Urgencias").
module MedicalSpecialties
  LIST = [
    { name: "Medicina General", description: "Casos clinicos generales del simulador ENARM" },
    { name: "Medicina de Urgencias", description: "Atencion inicial, estabilizacion y reanimacion del paciente agudo" },
    { name: "Medicina Familiar", description: "Atencion primaria integral y continua del individuo y su familia" },
    { name: "Medicina Interna", description: "Atencion integral del adulto con patologias medicas complejas" },
    { name: "Pediatría", description: "Atencion medica integral desde el recien nacido hasta la adolescencia" },
    { name: "Ginecología y Obstetricia", description: "Salud reproductiva, embarazo, parto y patologia ginecólogica medico-quirurgica" },
    { name: "Cirugía General", description: "Manejo quirurgico de patologias abdominales, de urgencia, cuello y tejidos blandos" },
    { name: "Anestesiología", description: "Manejo perioperatorio, anestesia clinica, reanimacion y medicina del dolor" },
    { name: "Oftalmología", description: "Diagnostico y microcirugia de las enfermedades oculares y de la via visual" },
    { name: "Otorrinolaringología y Cirugía de Cabeza y Cuello", description: "Manejo medico-quirurgico de oido, nariz, senos paranasales, faringe, laringe y cuello" },
    { name: "Cardiología", description: "Enfermedades del corazon y del sistema cardiovascular" },
    { name: "Neurología", description: "Enfermedades del sistema nervioso central y periferico" },
    { name: "Neumología", description: "Diagnostico y tratamiento de las enfermedades del aparato respiratorio" },
    { name: "Dermatología", description: "Enfermedades de la piel, el pelo y las unas" },
    { name: "Psiquiatría", description: "Prevencion, diagnostico y tratamiento de los trastornos mentales" },
    { name: "Geriatría", description: "Atencion especializada e interdisciplinaria del adulto mayor" },
    { name: "Genética Médica", description: "Diagnostico y asesoramiento de enfermedades hereditarias, cromosomicas y congenitas" },
    { name: "Medicina de Rehabilitación", description: "Recuperacion funcional neuromusculoesqueletica y medicina fisica" },
    { name: "Medicina de la Actividad Física y Deportiva", description: "Evaluacion funcional y lesiones asociadas al ejercicio y al deporte" },
    { name: "Medicina Paliativa", description: "Control de sintomas y atencion integral de pacientes con enfermedades avanzadas" },
    { name: "Audiología, Otoneurología y Foniatría", description: "Trastornos de la audicion, el equilibrio, la voz y el lenguaje" },
    { name: "Imagenología Diagnóstica y Terapéutica", description: "Diagnostico por imagen (radiologia, ultrasonido, TC, RM) y procedimientos intervencionistas" },
    { name: "Anatomía Patológica", description: "Diagnostico histopatologico, citopatologico y molecular de biopsias y piezas quirurgicas" },
    { name: "Patología Clínica", description: "Direccion medica del laboratorio clinico, medicina transfusional y pruebas diagnosticas" },
    { name: "Medicina Nuclear e Imagenología Molecular", description: "Aplicaciones diagnosticas (PET/SPECT) y terapeuticas con radiofarmacos" },
    { name: "Radio Oncología", description: "Tratamiento oncologico especializado mediante radioterapia externa y braquiterapia" },
    { name: "Medicina Legal", description: "Peritaje medico-forense y marco legal de la practica clinica" },
    { name: "Epidemiología", description: "Vigilancia epidemiologica, investigacion de brotes y analisis de salud poblacional" },
    { name: "Medicina Preventiva", description: "Programas estrategicos de prevencion, vacunacion y salud publica hospitalaria" },
    { name: "Medicina del Trabajo y Ambiental", description: "Salud ocupacional, riesgos laborales, ergonomia y dictaminacion medico-laboral" },
    { name: "Calidad de la Atención Clínica", description: "Seguridad del paciente, gestion clinica y mejora continua en instituciones de salud" }
  ].freeze

  NAMES = LIST.map { |specialty| specialty[:name] }.freeze

  # Categorias legadas (nombres viejos que ya viven en la base de produccion) ->
  # nombre canonico actual. Se RENOMBRA la fila legada conservando el id (y por
  # tanto sus casos clinicos, preguntas, examenes y flashcards); no se reasigna
  # nada.
  #
  # El mapeo es explicito a proposito: bajo la collation utf8mb4_unicode_ci
  # "Pediatria" y "Pediatría" cuentan como iguales, asi que buscar solo el
  # nombre canonico encontraria la fila legada sin corregir la grafia.
  LEGACY_RENAMES = [
    { from: "General",   to: "Medicina General" },
    { from: "Pediatria", to: "Pediatría" },
    { from: "Urgencias", to: "Medicina de Urgencias" }
  ].freeze

  # Se lanza si al renombrar encontramos el legado y el destino como filas
  # distintas: renombrar dejaria duplicados silenciosos, asi que se aborta.
  class LegacyCollisionError < StandardError; end

  # Crea/renombra de forma idempotente. Todo en una transaccion: si hay una
  # colision, no se aplica nada.
  def self.seed!
    ActiveRecord::Base.transaction do
      rename_legacy!
      create_missing!
    end
  end

  # Renombra las filas legadas conservando el id. Distingue el caso "mismo id"
  # (ya renombrada / unica fila) de la colision real (dos filas distintas).
  def self.rename_legacy!
    LEGACY_RENAMES.each do |mapping|
      legacy = mapping[:from].strip.titleize
      canonical = mapping[:to].strip.titleize

      # Con collation ci, un solo termino puede hacer match con ambos nombres
      # (p.ej. Pediatría/Pediatria); se consultan juntos y deduplicados.
      rows = Category.where(name: [ legacy, canonical ]).to_a
      next if rows.empty?

      if rows.size > 1
        raise LegacyCollisionError,
              "Colision al renombrar '#{legacy}' -> '#{canonical}': existen " \
              "#{rows.map { |c| "##{c.id}:#{c.name}" }.join(', ')}. " \
              "Resuelvelo a mano (deja solo una) antes de correr el seed."
      end

      row = rows.first
      # Si ya tiene el nombre canonico (o la unica fila es el destino), nada que hacer.
      next if row.name == canonical

      previous = row.name
      row.update!(name: canonical)
      puts "Renombrada categoria ##{row.id}: '#{previous}' -> '#{row.name}' (id conservado)."
    end
  end

  # Crea las que faltan. Idempotente: no duplica ni pisa descripciones existentes.
  def self.create_missing!
    LIST.each do |specialty|
      name = specialty[:name].strip.titleize
      Category.find_or_create_by!(name: name) do |category|
        category.description = specialty[:description]
      end
    end
  end
end
