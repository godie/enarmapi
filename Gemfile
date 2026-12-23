source "https://rubygems.org"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.4"
# Use sqlite3 as the database for Active Record
# gem "sqlite3", ">= 1.4"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"
# Build JSON APIs with ease [https://github.com/rails/jbuilder]
# gem "jbuilder"
# Use Redis adapter to run Action Cable in production
# gem "redis", ">= 4.0.1"

# Use Kredis to get higher-level data types in Redis [https://github.com/rails/kredis]
# gem "kredis"

# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]

gem "bcrypt", "~> 3.1.22"
gem "jwt", "~> 3.5.0"


# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ mswin mswin64 mingw x64_mingw jruby ]

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

# Use Active Storage variants [https://guides.rubyonrails.org/active_storage_overview.html#transforming-images]
# gem "image_processing", "~> 1.2"

# Use Rack CORS for handling Cross-Origin Resource Sharing (CORS), making cross-origin Ajax possible
gem "rack-cors"

gem "will_paginate"
gem "gemini-ai"
gem "google-id-token"

# Pagos (Stripe MX: tarjetas mexicanas en MXN)
gem "stripe", "~> 22.0"
gem "posthog-ruby"

# Facebook API Client
gem "koala"

# MySQL para development, test y production. Ver docs/archive/POSTGRESQL_MIGRATION.md para volver a PostgreSQL.
gem "mysql2", "~> 0.5"

# Almacenamiento de archivos (Active Storage) en Cloudflare R2 (S3-compatible).
# Ver config/storage.yml y docs/storage-r2.md. Ver enarmapi#197.
gem "aws-sdk-s3", require: false

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri mswin mswin64 mingw x64_mingw ], require: "debug/prelude"

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", "~> 8.1", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false

  # Solo necesario si se vuelve a PostgreSQL (ver docs/archive/POSTGRESQL_MIGRATION.md)
  # gem "pg"
end

group :test do
  gem "simplecov", require: false
  # DatabaseCleaner: Actualmente no se usa (usamos transacciones en su lugar)
  # Solo necesario si usas múltiples conexiones de DB o threads en tests
  gem "database_cleaner-active_record"
  gem "webmock"
  gem "mocha"
  gem "minitest"
  # minitest 6 extracted Minitest::Mock into its own gem
  gem "minitest-mock"
end
