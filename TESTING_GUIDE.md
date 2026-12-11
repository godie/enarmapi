# Guía de Testing - ENARM API

## Estado Actual

El proyecto actualmente usa **Minitest** como framework de testing, junto con:
- **SimpleCov**: Para cobertura de código (mínimo 80%)
- **Mocha**: Para mocks y stubs
- **WebMock**: Para mockear requests HTTP
- **DatabaseCleaner**: Para limpiar la base de datos entre tests (actualmente desactivado en favor de transacciones)

## Minitest vs RSpec: Evaluación

### Minitest (Framework Actual)

**Ventajas:**
- ✅ **Ligero y rápido**: Parte del core de Ruby, sin dependencias adicionales
- ✅ **Sintaxis simple**: Más cercano a Ruby puro, fácil de aprender
- ✅ **Menos "magia"**: Código más explícito y fácil de entender
- ✅ **Mejor rendimiento**: Generalmente más rápido que RSpec
- ✅ **Integración nativa con Rails**: Rails viene con Minitest por defecto
- ✅ **Menos dependencias**: Menos gemas en el Gemfile

**Desventajas:**
- ❌ **Sintaxis menos expresiva**: Los tests pueden ser más verbosos
- ❌ **Menos "DSL sugar"**: No tiene la sintaxis `describe`, `context`, `it` de RSpec
- ❌ **Menos plugins**: Ecosistema más pequeño que RSpec
- ❌ **Menos documentación**: Menos recursos y ejemplos en línea

### RSpec (Alternativa)

**Ventajas:**
- ✅ **Sintaxis más expresiva**: `describe`, `context`, `it`, `expect` son más legibles
- ✅ **Mejor para BDD**: Diseñado específicamente para Behavior-Driven Development
- ✅ **Ecosistema más grande**: Más gemas y plugins disponibles
- ✅ **Mejor documentación**: Más recursos, tutoriales y ejemplos
- ✅ **Matchers más ricos**: Más opciones para hacer assertions

**Desventajas:**
- ❌ **Más pesado**: Más dependencias y más lento
- ❌ **Más "magia"**: Puede ser más difícil de entender para desarrolladores nuevos
- ❌ **Curva de aprendizaje**: Requiere aprender su DSL específica
- ❌ **Migración costosa**: Cambiar de Minitest a RSpec requiere reescribir todos los tests

## Recomendación

### Para este proyecto: **MANTENER Minitest**

**Razones:**
1. **Ya tienes una base sólida**: El proyecto ya tiene tests funcionando con Minitest
2. **Costo de migración**: Reescribir todos los tests sería muy costoso y no aporta valor inmediato
3. **Minitest es suficiente**: Para la mayoría de proyectos Rails, Minitest es completamente adecuado
4. **Rendimiento**: Minitest es más rápido, lo cual es importante cuando el proyecto crece
5. **Simplicidad**: Menos dependencias = menos problemas de compatibilidad

### Cuándo considerar RSpec

Considera migrar a RSpec solo si:
- El equipo tiene experiencia previa con RSpec y prefiere su sintaxis
- Necesitas funcionalidades específicas de RSpec que Minitest no puede proporcionar
- Estás empezando un proyecto desde cero y el equipo prefiere RSpec

## Mejoras Implementadas

### 1. Test Helper Mejorado

- ✅ Configuración mejorada de SimpleCov con filtros apropiados
- ✅ Uso de transacciones en lugar de DatabaseCleaner (más rápido)
- ✅ Helpers adicionales para tests de integración
- ✅ Configuración de WebMock para permitir conexiones locales

### 2. Estructura de Tests

```
test/
├── controllers/          # Tests de controladores (integración)
├── models/              # Tests de modelos (unitarios)
├── services/            # Tests de servicios
├── fixtures/            # Datos de prueba
└── support/             # Helpers y utilidades
    └── authentication_helpers.rb
```

## Cómo Agregar Nuevos Tests

### 1. Test de Modelo

```ruby
# test/models/user_test.rb
require "test_helper"

class UserTest < ActiveSupport::TestCase
  # Cargar fixtures si es necesario
  fixtures :users

  test "should validate presence of email" do
    user = User.new(username: "test", password: "password")
    assert_not user.valid?
    assert_includes user.errors[:email], "can't be blank"
  end

  test "should create user with valid attributes" do
    user = User.new(
      username: "testuser",
      email: "test@example.com",
      password: "password123"
    )
    assert user.valid?
    assert user.save
  end
end
```

### 2. Test de Controlador

```ruby
# test/controllers/users_controller_test.rb
require "test_helper"

class UsersControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  test "should get index" do
    get users_url, headers: admin_auth_headers
    assert_json_response :success
    assert_not_nil json_response
  end

  test "should create user" do
    assert_difference("User.count") do
      post users_url,
           params: { user: { username: "newuser", email: "new@example.com", password: "password" } },
           headers: admin_auth_headers,
           as: :json
    end
    assert_json_response :created
  end

  test "should not create user without authentication" do
    post users_url, params: { user: { username: "test" } }, as: :json
    assert_response :unauthorized
  end
end
```

### 3. Test de Servicio

```ruby
# test/services/my_service_test.rb
require "test_helper"

class MyServiceTest < ActiveSupport::TestCase
  test "should perform service action" do
    result = MyService.call(param1: "value1")
    assert_not_nil result
    assert result.success?
  end

  test "should handle errors gracefully" do
    assert_raises(MyService::Error) do
      MyService.call(invalid: "data")
    end
  end
end
```

### 4. Test con Mocks (Mocha)

```ruby
# test/services/external_api_service_test.rb
require "test_helper"

class ExternalApiServiceTest < ActiveSupport::TestCase
  test "should call external API" do
    mock_response = { status: 200, body: { data: "test" } }
    
    ExternalApiClient.expects(:get).returns(mock_response)
    
    result = ExternalApiService.fetch_data
    assert_equal "test", result[:data]
  end
end
```

### 5. Test con WebMock

```ruby
# test/services/http_service_test.rb
require "test_helper"

class HttpServiceTest < ActiveSupport::TestCase
  test "should make HTTP request" do
    stub_request(:get, "https://api.example.com/data")
      .to_return(status: 200, body: { result: "success" }.to_json)
    
    response = HttpService.get("https://api.example.com/data")
    assert_equal "success", response["result"]
  end
end
```


## Helpers Disponibles

### AuthenticationHelpers

```ruby
# En tests de integración
admin_headers = admin_auth_headers
player_headers = player_auth_headers

# Con usuario específico
admin = User.create!(...)
admin_headers = admin_auth_headers(admin)
```

### Helpers de IntegrationTest

```ruby
# Verificar respuesta JSON
assert_json_response :success  # Verifica status y content-type

# Obtener respuesta parseada
data = json_response
assert_equal "value", data["key"]
```

## Mejores Prácticas

### 1. Nombres Descriptivos
```ruby
# ✅ Bueno
test "should return error when email is invalid"

# ❌ Malo
test "test email"
```

### 2. Un Test, Una Aserción (cuando sea posible)
```ruby
# ✅ Bueno - tests separados
test "should validate presence of email"
test "should validate format of email"

# ⚠️ Aceptable - múltiples aserciones relacionadas
test "should create user with all attributes" do
  user = User.create!(...)
  assert user.persisted?
  assert_equal "test@example.com", user.email
  assert user.valid?
end
```

### 3. Usar Fixtures o Factory Methods
```ruby
# Con fixtures
user = users(:admin)

# O crear datos en setup
setup do
  @user = User.create!(username: "test", email: "test@example.com", password: "password")
end
```

### 4. Limpiar Después de Tests
- Las transacciones se revierten automáticamente
- No necesitas limpiar manualmente a menos que uses `use_transactional_tests = false`

### 5. Cobertura de Código
- Mantén al menos 80% de cobertura (configurado en SimpleCov)
- Ejecuta `bundle exec rails test` para ver el reporte de cobertura

## Ejecutar Tests

```bash
# Todos los tests
bundle exec rails test

# Tests específicos
bundle exec rails test test/models/user_test.rb
bundle exec rails test test/models/user_test.rb:27  # Línea específica

# Tests de un directorio
bundle exec rails test test/controllers/

# Con verbose output
bundle exec rails test -v

# Sin paralelización (útil para debugging)
PARALLEL_WORKERS=1 bundle exec rails test
```

## Troubleshooting

### Problema: Tests fallan por conexión a base de datos
**Solución**: Asegúrate de que MySQL esté corriendo (el proyecto usa MySQL, ver `config/database.yml`):
```bash
# Con Docker Compose
docker compose up -d database

# O localmente: MySQL en el puerto 3306
```

### Problema: Tests fallan por fixtures
**Solución**: Verifica que los fixtures estén correctamente definidos y que las relaciones estén bien configuradas.

### Problema: SimpleCov muestra cobertura incorrecta
**Solución**: Limpia el directorio `coverage/` y ejecuta los tests de nuevo:
```bash
rm -rf coverage/
bundle exec rails test
```

### Problema: Tests paralelos causan problemas
**Solución**: Desactiva la paralelización temporalmente:
```ruby
# En test_helper.rb
parallelize(workers: 1)
```

## Recursos Adicionales

- [Minitest Documentation](https://github.com/minitest/minitest)
- [Rails Testing Guide](https://guides.rubyonrails.org/testing.html)
- [SimpleCov Documentation](https://github.com/simplecov-ruby/simplecov)
- [Mocha Documentation](https://github.com/freerange/mocha)
