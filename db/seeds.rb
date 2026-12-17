# Este archivo carga lo que la app necesita para arrancar:
#
#   - Logros (datos de producto: el jugador los gana) -> db/seeds/achievements.rb
#   - Datos de DEMO (categoria de ejemplo, caso de trauma) -> solo dev/test
#   - Usuario admin: en produccion solo si el operador define ADMIN_EMAIL y
#     ADMIN_PASSWORD (nunca con valores por defecto).
#
# En produccion NO se cargan datos de demo: `db:prepare` puede correr este
# archivo en una base nueva (ver enarmapi#191).
#
# Las especialidades medicas NO van aqui: se cargan con la tarea explicita
# `bin/rails db:seed:specialties` (db/seeds/specialties.rb).

# --- Logros (producto, en todos los entornos) ---
load Rails.root.join("db/seeds/achievements.rb")

# --- Datos de demo (solo dev/test) ---
if Rails.env.production?
  puts "SKIP: datos de demo no se cargan en produccion."
  puts "      Para las especialidades medicas: bin/rails db:seed:specialties"
else
  puts "--- Seeding Categories and Clinical Cases (demo) ---"
  # Nombre canonico de la especialidad (el que deja db:seed:specialties tras
  # renombrar la categoria legada 'Urgencias'). El demo NO debe recrear el
  # nombre legado: eso dejaria dos categorias de urgencias.
  urgencias_name = "Medicina de Urgencias".strip.titleize
  urgencias_category = Category.find_or_create_by!(name: urgencias_name) do |cat|
    puts "Creating category: #{urgencias_name}"
  end
  puts "Using category: #{urgencias_category.name} (ID: #{urgencias_category.id})"

  ClinicalCase.find_or_create_by!(name: 'Caso de Trauma Básico', category: urgencias_category) do |cc|
    cc.description = 'Paciente llega a urgencias después de un accidente de tráfico.'
    puts "Creating clinical case: #{cc.name} in category #{urgencias_category.name}"
  end
  puts "--- Categories and Clinical Cases Seeding Completed ---"
end

# --- Admin User Creation ---
# ADMIN_EMAIL, ADMIN_USERNAME y ADMIN_PASSWORD. En produccion se exigen
# explicitos: nunca se crea un admin con contrasena de desarrollo.
admin_email = ENV['ADMIN_EMAIL']
admin_username = ENV['ADMIN_USERNAME'] || 'admin'
admin_password = ENV['ADMIN_PASSWORD']

if Rails.env.production? && (admin_email.blank? || admin_password.blank?)
  puts "SKIP: no se crea admin en produccion sin ADMIN_EMAIL y ADMIN_PASSWORD."
else
  admin_email ||= 'admin@example.com'
  admin_password ||= 'password'

  puts "Attempting to create or find admin user: #{admin_username} (#{admin_email})"

  admin_user = User.find_or_initialize_by(email: admin_email)

  if admin_user.new_record?
    admin_user.username = admin_username
    admin_user.password = admin_password
    admin_user.password_confirmation = admin_password
    if admin_user.save
      puts "Admin user '#{admin_username}' created successfully with email '#{admin_email}'."
    else
      puts "ERROR: Could not create admin user '#{admin_username}'. Errors: #{admin_user.errors.full_messages.join(", ")}"
    end
  else
    puts "Admin user '#{admin_username}' with email '#{admin_email}' already exists."
    # La contrasena solo se reescribe en dev/test: en produccion se cambia por
    # la API de usuarios.
    if (Rails.env.development? || Rails.env.test?) && admin_password.present?
      admin_user.password = admin_password
      admin_user.password_confirmation = admin_password
      if admin_user.save
        puts "Password for admin user '#{admin_username}' has been updated (dev/test only)."
      else
        puts "ERROR: Could not update password for admin user '#{admin_username}'. Errors: #{admin_user.errors.full_messages.join(", ")}"
      end
    end
  end
end
# --- End Admin User Creation ---
