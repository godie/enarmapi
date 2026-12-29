# frozen_string_literal: true

module Achievements
  class UnlockService
    def initialize(user, criteria_types: nil, category_ids: nil)
      @user = user
      @criteria_types = criteria_types.nil? ? nil : Array(criteria_types).map(&:to_s)
      @category_ids = category_ids.nil? ? nil : Array(category_ids).map(&:to_i).uniq
    end

    def call
      return [] if @criteria_types&.empty?
      return [] if @criteria_types == [ "category_accuracy" ] && @category_ids&.empty?

      candidates = load_unearned_candidates
      return [] if candidates.empty?

      preload_category_accuracy_data(candidates)

      unlocked_achievements = []
      candidates.each do |achievement|
        next unless criteria_met?(achievement)

        unlocked_achievements << achievement if award_achievement(achievement)
      end
      unlocked_achievements
    end

    private

    def load_unearned_candidates
      unearned_achievements = Achievement
        .where.not(id: @user.user_achievements.select(:achievement_id))
        .order(:id)
        .to_a

      unearned_achievements.select { |achievement| matches_filters?(achievement) }
    end

    def matches_filters?(achievement)
      criteria = achievement.criteria.with_indifferent_access
      type = criteria[:type].to_s

      return false if @criteria_types && !@criteria_types.include?(type)
      return false if type == "category_accuracy" && @category_ids && !@category_ids.include?(criteria[:category_id].to_i)

      true
    end

    def preload_category_accuracy_data(candidates)
      category_accuracy_candidates = candidates.select do |achievement|
        achievement.criteria.with_indifferent_access[:type].to_s == "category_accuracy"
      end
      return if category_accuracy_candidates.empty?

      candidate_category_ids = category_accuracy_candidates.map do |achievement|
        achievement.criteria.with_indifferent_access[:category_id].to_i
      end.uniq

      @distinct_exam_counts_by_category = @user.user_exams.complete
        .joins(:exam)
        .where(exams: { category_id: candidate_category_ids })
        .group("exams.category_id")
        .distinct
        .count(:exam_id)

      eligible_category_ids = category_accuracy_candidates.filter_map do |achievement|
        criteria = achievement.criteria.with_indifferent_access
        category_id = criteria[:category_id].to_i
        min_exams_in_category = (criteria[:min_exams_in_category] || 1).to_i

        category_id if (@distinct_exam_counts_by_category[category_id] || 0) >= min_exams_in_category
      end.uniq

      @category_accuracy_stats = if eligible_category_ids.any?
        fetch_category_accuracy_stats(eligible_category_ids)
      else
        {}
      end
    end

    def fetch_category_accuracy_stats(category_ids)
      ranked_attempts = @user.user_answers
        .joins(:question)
        .merge(Question.visible_to_players.left_joins(:clinical_case))
        .where("COALESCE(questions.category_id, clinical_cases.category_id) IN (?)", category_ids)
        .select(
          "COALESCE(questions.category_id, clinical_cases.category_id) AS effective_category_id",
          "user_answers.is_correct",
          "ROW_NUMBER() OVER (PARTITION BY user_answers.question_id ORDER BY user_answers.created_at DESC, user_answers.id DESC) AS attempt_rank"
        )

      rows = UserAnswer.unscoped
        .from(ranked_attempts, :ranked_user_answers)
        .where(ranked_user_answers: { attempt_rank: 1 })
        .group("ranked_user_answers.effective_category_id")
        .pluck(
          Arel.sql("ranked_user_answers.effective_category_id"),
          Arel.sql("COUNT(*)"),
          Arel.sql("COALESCE(SUM(CASE WHEN ranked_user_answers.is_correct = TRUE THEN 1 ELSE 0 END), 0)")
        )

      rows.each_with_object({}) do |(category_id, total_count, correct_count), stats|
        stats[category_id.to_i] = {
          total: total_count.to_i,
          correct: correct_count.to_i
        }
      end
    end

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

    def completed_exams_count
      @completed_exams_count = @user.user_exams.complete.count if @completed_exams_count.nil?
      @completed_exams_count
    end

    def check_exams_completed(criteria)
      required_count = criteria[:count].to_i
      completed_exams_count >= required_count
    end

    def check_category_accuracy(criteria)
      category_id = criteria[:category_id].to_i
      accuracy_threshold = criteria[:accuracy_threshold].to_f
      min_exams_in_category = (criteria[:min_exams_in_category] || 1).to_i

      distinct_exams_taken_count = @distinct_exam_counts_by_category[category_id] || 0
      return false if distinct_exams_taken_count < min_exams_in_category

      stats = @category_accuracy_stats[category_id]
      return false if stats.nil? || stats[:total].zero?

      accuracy = (stats[:correct].to_f / stats[:total]) * 100
      accuracy >= accuracy_threshold
    end
  end
end
