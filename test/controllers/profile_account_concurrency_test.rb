require "test_helper"
require "timeout"

# Carreras reales contra los endpoints: dos sesiones de integracion
# independientes, cada una con su propia conexion, sin transaccion envolvente.
# Ver enarmapi#200 / PR #204 (fix forward).
class ProfileAccountConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    @suffix = SecureRandom.hex(4)
    @user = User.create!(
      name: "Race User", email: "race-#{@suffix}@example.com",
      username: "race_#{@suffix}", password: "password123", password_confirmation: "password123"
    )
    @headers = admin_auth_headers(@user)
  end

  teardown do
    @user.destroy! if @user&.persisted?
  end

  # Dos peticiones reales simultaneas, sincronizadas en una barrera.
  def race(path, params_list, method: :patch)
    ready = Queue.new
    go = Queue.new
    results = Queue.new

    threads = params_list.map do |params|
      Thread.new do
        session = ActionDispatch::Integration::Session.new(Rails.application)
        ready << true
        go.pop
        session.public_send(method, path, params: params, headers: @headers, as: :json)
        results << [ session.response.status, session.response.body ]
      rescue StandardError => e
        results << [ :error, "#{e.class}: #{e.message}" ]
      ensure
        # Si la barrera falla, desbloquear al hermano para no colgar CI.
        go << true
      end
    end
    begin
      threads.each { |_t| Timeout.timeout(10) { ready.pop } }
      threads.each { |_t| go << true }
      threads.each { |t| Timeout.timeout(20) { t.join } }
      Array.new(results.size) { results.pop }
    ensure
      # Un timeout antes del join no debe dejar hilos vivos en teardown.
      threads.each do |t|
        go << true unless t.join(0.1)
        t.kill unless t.join(0.1)
      end
    end
  end

  test "exactly one concurrent username change wins" do
    results = race("/users/me/username", [
      { username: "gana_#{@suffix}" },
      { username: "pierde_#{@suffix}" }
    ])

    assert_equal [ 200, 422 ].sort, results.map(&:first).sort,
                 "solo un cambio debe ganar: #{results.inspect}"
    @user.reload
    assert @user.username_changed_at.present?
    if @user.username == "gana_#{@suffix}"
      assert_not User.exists?(username: "pierde_#{@suffix}"), "el username perdedor no debe persistirse"
    else
      assert_not User.exists?(username: "gana_#{@suffix}"), "el username perdedor no debe persistirse"
    end
  end

  test "two concurrent password changes against the same old password: one wins" do
    results = race("/users/me/password", [
      { current_password: "password123", password: "clave_uno_#{@suffix}", password_confirmation: "clave_uno_#{@suffix}" },
      { current_password: "password123", password: "clave_dos_#{@suffix}", password_confirmation: "clave_dos_#{@suffix}" }
    ], method: :post)

    statuses = results.map(&:first)
    assert_equal 1, statuses.count(200),
                 "solo un cambio debe ganar: #{results.inspect}"
    # El perdedor falla con 403 (contrasena actual ya cambio dentro de with_lock)
    # o con 401 (JWT revocado por incremento de token_version si autentico despues del commit).
    loser_status = (statuses - [ 200 ]).first
    assert_includes [ 401, 403 ], loser_status,
                    "el segundo cambio debe ser rechazado con 401 o 403: #{results.inspect}"
    @user.reload
    assert_equal 1, @user.token_version, "token_version debe incrementarse exactamente una vez"
    assert_not @user.authenticate("password123"), "la contrasena vieja debe dejar de servir"
    assert !!@user.authenticate("clave_uno_#{@suffix}") ^ !!@user.authenticate("clave_dos_#{@suffix}"),
           "solo una clave debe estar activa"
  end
end
