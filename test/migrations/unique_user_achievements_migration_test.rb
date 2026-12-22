require "test_helper"
require Rails.root.join("db/migrate/20261222000004_enforce_unique_user_achievements_and_backfill_completed_user_exams")

class UniqueUserAchievementsMigrationTest < ActiveSupport::TestCase
  # MySQL ejecuta DDL (add_index/drop_index) con commit implicito, lo que
  # invalida los savepoints de los tests transaccionales.
  self.use_transactional_tests = false
  fixtures :users, :achievements

  MIGRATION = EnforceUniqueUserAchievementsAndBackfillCompletedUserExams
  INDEX = [ :user_id, :achievement_id ]

  setup do
    @user = users(:player_one)
    @achievement = achievements(:exams_completed_1)
  end

  test "up raises and deletes nothing when duplicate achievement rows exist" do
    remove_index_if_present
    UserAchievement.delete_all
    columns = "user_id, achievement_id, created_at, updated_at"
    now = ActiveRecord::Base.connection.quote(Time.current)
    execute("INSERT INTO user_achievements (#{columns}) VALUES (#{@user.id}, #{@achievement.id}, #{now}, #{now})")
    execute("INSERT INTO user_achievements (#{columns}) VALUES (#{@user.id}, #{@achievement.id}, #{now}, #{now})")

    error = assert_raises(ActiveRecord::IrreversibleMigration) { MIGRATION.new.up }
    assert_includes error.message, "duplicados"
    assert_equal 2, UserAchievement.where(user_id: @user.id, achievement_id: @achievement.id).count,
                 "la migracion no debe borrar filas"
  ensure
    UserAchievement.delete_all
    add_index_unless_present
  end

  test "up adds the unique index which prevents a second award" do
    # El schema de test ya trae el indice: se quita primero para ejercitar
    # realmente el add_index de la migracion.
    remove_index_if_present
    UserAchievement.delete_all
    assert_not ActiveRecord::Base.connection.index_exists?(:user_achievements, INDEX, unique: true)

    MIGRATION.new.up
    assert ActiveRecord::Base.connection.index_exists?(:user_achievements, INDEX, unique: true)

    UserAchievement.create!(user: @user, achievement: @achievement)
    now = ActiveRecord::Base.connection.quote(Time.current)
    sql = "INSERT INTO user_achievements (user_id, achievement_id, created_at, updated_at) " \
          "VALUES (#{@user.id}, #{@achievement.id}, #{now}, #{now})"
    assert_raises(ActiveRecord::RecordNotUnique) do
      ActiveRecord::Base.connection.execute(sql)
    end
  ensure
    # Restaurar filas e indice aunque la prueba falle a mitad, para no dejar
    # el esquema compartido alterado para el resto de la suite.
    UserAchievement.delete_all
    add_index_unless_present
  end

  test "down removes only the unique index" do
    add_index_unless_present
    MIGRATION.new.down
    assert_not ActiveRecord::Base.connection.index_exists?(:user_achievements, INDEX, unique: true)
  ensure
    add_index_unless_present
  end

  private

  def execute(sql)
    ActiveRecord::Base.connection.execute(sql)
  end

  def remove_index_if_present
    if ActiveRecord::Base.connection.index_exists?(:user_achievements, INDEX, unique: true)
      ActiveRecord::Base.connection.remove_index(:user_achievements, INDEX)
    end
  end

  def add_index_unless_present
    unless ActiveRecord::Base.connection.index_exists?(:user_achievements, INDEX, unique: true)
      ActiveRecord::Base.connection.add_index(:user_achievements, INDEX, unique: true)
    end
  end
end
