# Lista fija de especialidades medicas (convocatoria ENARM 2026) mas las
# subespecialidades clasicas que el simulador usa como categoria.
#
# Las especialidades casi no cambian, asi que viven en los seeds: se crean una
# vez con find_or_create_by! (idempotente) y no se tocan despues.
#
# IMPORTANTE: la lista debe estar CONFIRMADA antes de correr db:seed en
# produccion.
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
    { name: "Ginecología y Obstetricia", description: "Salud reproductiva, embarazo, parto y patologia ginecológica medico-quirurgica" },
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

  # Crea las especialidades que faltan. Es idempotente: correrlo varias veces
  # no crea duplicados ni pisa la descripcion de las que ya existen.
  def self.seed!
    LIST.each do |specialty|
      # El modelo normaliza con titleize al guardar: se busca con el mismo
      # criterio para no duplicar por diferencias de mayusculas.
      name = specialty[:name].strip.titleize
      Category.find_or_create_by!(name: name) do |category|
        category.description = specialty[:description]
      end
    end
  end
end

MedicalSpecialties.seed!
