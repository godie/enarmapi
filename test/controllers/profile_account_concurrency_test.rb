require "test_helper"

# Carreras de cambio de contrasena/username con conexiones independientes.
# Ver enarmapi#200 (review PR #204).
class ProfileAccountConcurrencyTest < ActiveSupport::TestCase
  # Los hilos necesitan ver los cambios confirmados: sin transaccion envolvente.
  self.use_transactional_tests = false

  setup do
    @suffix = SecureRandom.hex(4)
    @user = User.create!(
      name: "Race User", email: "race-#{@suffix}@example.com",
      username: "race_#{@suffix}", password: "password123", password_confirmation: "password123"
    )
  end

  teardown do
    @user.destroy! if @user&.persisted?
  end

  # Reproduce la logica del controlador: bloqueo, recarga, recheck, escritura.
  def change_username_in_thread(username)
    winner = false
    @user.with_lock do
      @user.reload
      if @user.username_changeable? && !username.casecmp?(@user.username.to_s)
        @user.update!(username: username, username_changed_at: Time.current)
        winner = true
      end
    end
    winner
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
    false
  end
  def change_password_in_thread(new_password, against:)
    winner = false
    @user.with_lock do
      @user.reload
      if @user.authenticate(against) && new_password != against
        @user.update!(password: new_password, password_confirmation: new_password)
        winner = true
      end
    end
    winner
  end

  test "exactly one concurrent username change wins" do
    results = []
    threads = [ "gana_#{@suffix}", "pierde_#{@suffix}" ].map do |name|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { results << change_username_in_thread(name) }
      end
    end
    threads.each(&:join)

    assert_equal 1, results.count(true), "solo un cambio debe ganar: #{results.inspect}"
    assert @user.reload.username_changed_at.present?
  end

  test "two concurrent password changes against the same old password: one wins" do
    results = []
    threads = [ "clave_uno_#{@suffix}", "clave_dos_#{@suffix}" ].map do |name|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          results << change_password_in_thread(name, against: "password123")
        end
      end
    end
    threads.each(&:join)

    assert_equal 1, results.count(true), "solo un cambio debe ganar: #{results.inspect}"
    @user.reload
    assert @user.authenticate("clave_uno_#{@suffix}") || @user.authenticate("clave_dos_#{@suffix}")
    assert_not @user.authenticate("password123"), "la contrasena vieja ya no debe servir"
  end
end
