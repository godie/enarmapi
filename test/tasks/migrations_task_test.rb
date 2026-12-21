require "test_helper"
require "rake"

# Ver enarmapi#208: el chequeo no filtra detalle de la base ni de migraciones.
class MigrationsTaskTest < ActiveSupport::TestCase
  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("migrations:check_pending")
    Rake::Task["migrations:check_pending"].reenable
  end

  test "the pending migration check passes when the schema is current" do
    out, err = capture_io { Rake::Task["migrations:check_pending"].invoke }
    assert_equal "Migraciones al dia\n", out
    assert_equal "", err
  end

  test "a pending migration aborts with a neutral message" do
    ActiveRecord::Migration.stubs(:check_all_pending!).raises(ActiveRecord::PendingMigrationError)
    Rake::Task["migrations:check_pending"].reenable
    error = assert_raises(SystemExit) do
      capture_io { Rake::Task["migrations:check_pending"].invoke }
    end
    assert_equal 1, error.status
  end
end
