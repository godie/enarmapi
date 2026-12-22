# frozen_string_literal: true

module Achievements
  class UnlockService
    def initialize(user)
      @user = user
    end

    def call
      unlocked_achievements = []
      Achievement.find_each do |achievement|
        next if @user.achievements.exists?(achievement.id)
        next unless criteria_met?(achievement)

        unlocked_achievements << achievement if award_achievement(achievement)
      end
      unlocked_achievements
    end

    private

    def award_achievement(achievement)
      UserAchievement.create!(user: @user, achievement: achievement)
      true
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      false
    end

    def criteria_met?(achievement)
      criteria = achievement.criteria.with_indifferent_access
      type = criteria[:type]

      case type
      when "exams_completed"
        check_exams_completed(criteria)
      when "category_accuracy"
        check_category_accuracy(criteria)
      when "correct_streak"
        false # Placeholder
      when "category_completion"
        false # Placeholder
      else
        Rails.logger.warn "Unknown achievement criteria type: #{type} for achievement #{achievement.id}"
        false
      end
    end

    def check_exams_completed(criteria)
      required_count = criteria[:count].to_i
      @user.user_exams.complete.count >= required_count
    end

    def check_category_accuracy(criteria)
      category_id = criteria[:category_id].to_i
      accuracy_threshold = criteria[:accuracy_threshold].to_f
      min_exams_in_category = (criteria[:min_exams_in_category] || 1).to_i

      user_exams_in_category = @user.user_exams.complete.joins(:exam)
                                        .where(exams: { category_id: category_id })

      distinct_exams_taken_count = user_exams_in_category.select(:exam_id).distinct.count

      return false if distinct_exams_taken_count < min_exams_in_category

      category_question_ids = Question.by_category(category_id).select(:id)
      ranked_attempts = @user.user_answers
                             .where(question_id: category_question_ids)
                             .select(
                               :is_correct,
                               "ROW_NUMBER() OVER (PARTITION BY user_answers.question_id ORDER BY user_answers.created_at DESC, user_answers.id DESC) AS attempt_rank"
                             )

      total_questions_in_category, correct_questions_in_category =
        UserAnswer.from(ranked_attempts, :ranked_user_answers)
                  .where(ranked_user_answers: { attempt_rank: 1 })
                  .pick(
                    Arel.sql("COUNT(*)"),
                    Arel.sql("COALESCE(SUM(CASE WHEN ranked_user_answers.is_correct = TRUE THEN 1 ELSE 0 END), 0)")
                  )

      return false if total_questions_in_category.to_i.zero?

      accuracy = (correct_questions_in_category.to_f / total_questions_in_category) * 100
      accuracy >= accuracy_threshold
    end
  end
end
