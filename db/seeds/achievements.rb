# Logros del juego. No son datos de demo: son producto (el jugador los gana), asi
# que se cargan en todos los entornos. Es idempotente: no duplica ni pisa los
# criterios a mano mas de lo necesario.
#
# La especialidad de urgencias se busca por el nombre canonico ("Medicina De
# Urgencias", tras el renombrado de la categoria legada 'Urgencias') y, por
# compatibilidad, por el nombre legado.
#
# Ver enarmapi#191.
puts "--- Seeding Achievements ---"

achievements_data = [
  {
    name: "Pionero del Saber",
    description: "Completa tu primer examen en cualquier categoría.",
    criteria: { type: "exams_completed", count: 1 },
    points: 10,
    icon_url: "default_icon_pioneer.png"
  },
  {
    name: "Estudiante Dedicado",
    description: "Completa 5 exámenes en total.",
    criteria: { type: "exams_completed", count: 5 },
    points: 50,
    icon_url: "default_icon_dedicated_student.png"
  },
  {
    name: "Maratonista de Exámenes",
    description: "Completa 10 exámenes en total.",
    criteria: { type: "exams_completed", count: 10 },
    points: 100,
    icon_url: "default_icon_marathoner.png"
  },
  {
    name: "Maestro de Urgencias",
    description: "Obtén una precisión del 80% o más en la especialidad de urgencias después de al menos 2 exámenes en ella.",
    # category_id se resuelve abajo
    criteria: { type: "category_accuracy", category_name: "Urgencias", accuracy_threshold: 80, min_exams_in_category: 2 },
    points: 75,
    icon_url: "default_icon_urgencias_master.png"
  }
  # {
  #   name: "Racha Imparable",
  #   description: "Consigue una racha de 10 respuestas correctas seguidas.",
  #   criteria: { type: "correct_streak", count: 10 },
  #   points: 60,
  #   icon_url: "default_icon_unstoppable_streak.png"
  # }
]

urgencias_seed_category = Category.find_by(name: "Medicina De Urgencias") ||
                          Category.find_by(name: "Urgencias")

if urgencias_seed_category
  achievements_data.each do |ach_data|
    ach_data[:criteria] = {} unless ach_data[:criteria].is_a?(Hash)

    if ach_data[:criteria][:type] == "category_accuracy" && ach_data[:criteria][:category_name] == "Urgencias"
      ach_data[:criteria][:category_id] = urgencias_seed_category.id
      ach_data[:criteria].delete(:category_name) # Clave temporal usada para resolverla
      puts "Configured 'Maestro de Urgencias' with category_id: #{urgencias_seed_category.id}"
    end
  end
else
  puts "WARN: no se encontro la especialidad de urgencias; 'Maestro de Urgencias' se omite."
  achievements_data.reject! { |ach_data| ach_data[:name] == "Maestro de Urgencias" }
end


achievements_data.each do |ach_data|
  achievement = Achievement.find_or_initialize_by(name: ach_data[:name])
  achievement.description = ach_data[:description]
  achievement.criteria = ach_data[:criteria]
  achievement.points = ach_data[:points]
  achievement.icon_url = ach_data[:icon_url]

  if achievement.new_record?
    if achievement.save
      puts "Created achievement: #{achievement.name}"
    else
      puts "ERROR creating achievement #{achievement.name}: #{achievement.errors.full_messages.join(", ")}"
    end
  elsif achievement.changed? # If it exists, update if data is different
    if achievement.save
      puts "Updated achievement: #{achievement.name}"
    else
      puts "ERROR updating achievement #{achievement.name}: #{achievement.errors.full_messages.join(", ")}"
    end
  else
    puts "Achievement #{achievement.name} already exists and is up-to-date."
  end
end

puts "--- Achievements Seeding Completed ---"
