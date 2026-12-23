require "test_helper"

# El ranking nacional agrega respuestas correctas por usuario en cada request;
# el indice cubrente evita leer filas completas de user_answers. Ver enarmapi#286.
class V2LeaderboardQueryPlanTest < ActiveSupport::TestCase
  INDEX_NAME = "index_user_answers_on_correct_user_question".freeze

  test "national leaderboard aggregate uses the covering index on user_answers" do
    assert ActiveRecord::Base.connection.index_exists?(
      :user_answers, [ :is_correct, :user_id, :question_id ], name: INDEX_NAME
    )

    sql = User.joins(V2LeaderboardController::SCORED_USERS_JOINS)
              .select(V2LeaderboardController::TOP_PLAYERS_SELECT)
              .order(Arel.sql(V2LeaderboardController::TOP_PLAYERS_ORDER))
              .limit(V2LeaderboardController::TOP_LIMIT).to_sql
    plan = ActiveRecord::Base.connection.explain(sql)

    answers_row = plan.lines.find { |line| line.include?("| user_answers ") }
    assert_not_nil answers_row, "plan inesperado:\n#{plan}"
    assert_includes answers_row, INDEX_NAME
    assert_includes answers_row, "Using index"
    assert_not_includes answers_row, "Using where"
  end
end
