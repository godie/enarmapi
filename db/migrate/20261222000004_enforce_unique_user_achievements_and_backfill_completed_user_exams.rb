class EnforceUniqueUserAchievementsAndBackfillCompletedUserExams < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      UPDATE user_exams
      SET status = 'completed'
      WHERE completed_at IS NOT NULL AND status IS NULL
    SQL

    execute <<~SQL
      DELETE ua
      FROM user_achievements ua
      LEFT JOIN (
        SELECT MIN(id) AS keep_id
        FROM user_achievements
        GROUP BY user_id, achievement_id
      ) kept ON ua.id = kept.keep_id
      WHERE kept.keep_id IS NULL
    SQL

    unless index_exists?(:user_achievements, [ :user_id, :achievement_id ], unique: true)
      add_index :user_achievements, [ :user_id, :achievement_id ], unique: true
    end
  end

  def down
    if index_exists?(:user_achievements, [ :user_id, :achievement_id ], unique: true)
      remove_index :user_achievements, [ :user_id, :achievement_id ]
    end
  end
end
