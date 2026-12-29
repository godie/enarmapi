require "test_helper"

module Achievements
  class UnlockServiceTest < ActiveSupport::TestCase
    # Load all fixtures for simplicity in service tests, or specify as needed
    fixtures :users, :achievements, :categories, :user_achievements, # Changed from players, player_achievements
             :exams, :user_exams, :questions, :answers, :clinical_cases # Changed from player_exams

    def setup
      # Using fixtures for user and achievements
      @player = users(:player_for_achievements) # Changed from players(:player_for_achievements)

      # Clean up any existing achievements, user_exams, and user_answers for this user
      # to ensure a clean state for each test concerning this specific user.
      UserAchievement.where(user: @player).destroy_all # Changed from PlayerAchievement, player
      UserExam.where(user: @player).destroy_all # Changed from PlayerExam, player
      UserAnswer.where(user: @player).destroy_all # Changed from PlayerAnswer, player

      # Achievements from fixtures
      @ach_exams_1 = achievements(:exams_completed_1) # Criteria: { type: "exams_completed", count: 1 }
      @ach_exams_5 = achievements(:exams_completed_5) # Criteria: { type: "exams_completed", count: 5 }
      @ach_urgencias_expert = achievements(:category_urgencias_expert) # Criteria linked to urgencias category

      @urgencias_category = categories(:urgencias) # Category from fixtures

      # Ensure criteria for urgencias expert is correctly linked if dynamic fixture loading didn't catch it
      # This is more of a safeguard if ActiveRecord::FixtureSet.identify didn't work as expected in yml
      if @ach_urgencias_expert.criteria["category_id"].blank? && @urgencias_category
         @ach_urgencias_expert.update!(criteria: @ach_urgencias_expert.criteria.merge(category_id: @urgencias_category.id))
         @ach_urgencias_expert.reload
      end

      # Clean up any existing achievements for this user to ensure clean test state
      UserAchievement.where(user: @player).destroy_all # Changed from PlayerAchievement, player
    end

    test "unlocks 'Pionero del Saber' (1 exam completed) achievement" do
      # Simulate user completing 1 exam
      # This requires creating related data like Exam, UserExam
      exam = Exam.create!(name: "Test Exam 1", category: @urgencias_category) # Assuming Exam model needs a category
      UserExam.create!(user: @player, exam: exam, status: "completed", score: 80, completed_at: Time.current) # Changed from PlayerExam, player

      assert_difference "UserAchievement.count", 1 do # Changed from PlayerAchievement.count
        unlocked = Achievements::UnlockService.new(@player).call
        assert_includes unlocked, @ach_exams_1, "Should unlock 'Pionero del Saber'"
      end

      assert @player.achievements.exists?(@ach_exams_1.id), "'Pionero del Saber' should be associated with the user"
    end

    test "unlocks 'Estudiante Dedicado' (5 exams completed) achievement" do
      # Simulate user completing 5 exams
      exam_category = @urgencias_category || Category.first || Category.create!(name: "General Test Category")
      5.times do |i|
        exam = Exam.create!(name: "Test Exam #{i+1}", category: exam_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: 70 + i*5, completed_at: Time.current) # Changed from PlayerExam, player
      end

      # It should unlock both 1 exam and 5 exams achievements if user had none
      # Expecting 2 achievements if the user starts with 0 exams completed.
      # If "Pionero del Saber" was already unlocked in a previous test/state for this user, adjust count.
      # For isolated test, we expect 2 (1 exam, 5 exams)

      # Ensure the user has no achievements before this specific test part
      UserAchievement.where(user: @player).destroy_all # Changed from PlayerAchievement, player

      expected_unlocks = [ @ach_exams_1, @ach_exams_5 ]

      assert_difference "UserAchievement.count", expected_unlocks.size do # Changed from PlayerAchievement.count
        unlocked = Achievements::UnlockService.new(@player).call
        expected_unlocks.each do |ach|
          assert_includes unlocked, ach, "Should unlock '#{ach.name}'"
        end
      end

      expected_unlocks.each do |ach|
        assert @player.achievements.exists?(ach.id), "'#{ach.name}' should be associated"
      end
    end

    test "does not unlock achievement if user already has it" do
      # Give user the achievement first
      UserAchievement.create!(user: @player, achievement: @ach_exams_1) # Changed from PlayerAchievement, player

      # Simulate completing 1 exam again
      exam = Exam.create!(name: "Test Exam Repeat", category: @urgencias_category)
      UserExam.create!(user: @player, exam: exam, status: "completed", score: 80, completed_at: Time.current) # Changed from PlayerExam, player

      assert_no_difference "UserAchievement.count" do # Changed from PlayerAchievement.count
        unlocked = Achievements::UnlockService.new(@player).call
        assert_empty unlocked, "Should not unlock any new achievements"
      end
    end

    test "unlocks 'Maestro de Urgencias' (category accuracy) achievement" do
      # Ensure the achievement criteria has the correct category_id
      unless @ach_urgencias_expert.criteria["category_id"] == @urgencias_category.id
        @ach_urgencias_expert.update!(criteria: @ach_urgencias_expert.criteria.merge("category_id" => @urgencias_category.id))
        @ach_urgencias_expert.reload
      end

      min_exams_needed = @ach_urgencias_expert.criteria["min_exams_in_category"].to_i # e.g. 2
      accuracy_threshold = @ach_urgencias_expert.criteria["accuracy_threshold"].to_f # e.g. 80

      # Simulate user taking exams in 'Urgencias' with high accuracy
      # Create questions and answers for these exams
      questions_per_exam = 5

      min_exams_needed.times do |i|
        exam = Exam.create!(name: "Urgencias Exam #{i+1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: accuracy_threshold.to_i + 5, completed_at: Time.current) # Changed from PlayerExam, player

        questions_per_exam.times do |j|
          question = Question.create!(
            clinical_case: ClinicalCase.create!(name: "Case U-#{i}-#{j}", category: @urgencias_category, description: "Desc U-#{i}-#{j}"),
            text: "Question U-#{i}-#{j}?"
          )
          # User answers 4 out of 5 correctly to get 80%
          # Or all correctly for >80%
          UserAnswer.create!( # Changed from PlayerAnswer, player
            user: @player,
            question: question,
            answer: Answer.create!(question: question, text: "Correct", is_correct: true), # Assuming Answer model
            is_correct: true # Assuming UserAnswer stores this directly
          )
        end
      end

      # Also check for "Pionero del Saber" and potentially others if counts match
      # For this test, we focus on "Maestro de Urgencias" specifically by ensuring other simpler ones are met
      # Or clear existing to only test this one. Let's clear for isolation.
      UserAchievement.where(user: @player).destroy_all # Changed from PlayerAchievement, player

      # The service will also award "Pionero del Saber" and potentially "Estudiante Dedicado"
      # if min_exams_needed meets those counts.
      # Let's assume min_exams_needed is 2 for Maestro de Urgencias.
      # Then Pionero del Saber (1 exam) will also be awarded.

      expected_new_achievements_count = 1 # for Maestro de Urgencias
      if min_exams_needed >= @ach_exams_1.criteria["count"].to_i && !@player.achievements.exists?(@ach_exams_1.id)
         expected_new_achievements_count +=1
      end
      if min_exams_needed >= @ach_exams_5.criteria["count"].to_i && !@player.achievements.exists?(@ach_exams_5.id)
         expected_new_achievements_count +=1
      end


      assert_difference "UserAchievement.count", expected_new_achievements_count do # Changed from PlayerAchievement.count
        unlocked = Achievements::UnlockService.new(@player).call
        assert_includes unlocked, @ach_urgencias_expert, "Should unlock 'Maestro de Urgencias'"
        if expected_new_achievements_count > 1 && min_exams_needed >= @ach_exams_1.criteria["count"].to_i
            assert_includes unlocked, @ach_exams_1, "Should also unlock 'Pionero del Saber'"
        end
      end

      assert @player.achievements.exists?(@ach_urgencias_expert.id), "'Maestro de Urgencias' should be associated"
    end

    test "does not unlock 'Maestro de Urgencias' if accuracy is too low" do
      min_exams_needed = @ach_urgencias_expert.criteria["min_exams_in_category"].to_i

      min_exams_needed.times do |i|
        exam = Exam.create!(name: "Low Score Urgencias Exam #{i+1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: 50, completed_at: Time.current) # Changed from PlayerExam, player

        question = Question.create!(
          clinical_case: ClinicalCase.create!(name: "Case U-Low-#{i}", category: @urgencias_category, description: "Desc U-Low-#{i}"),
          text: "Question U-Low-#{i}?"
        )
        UserAnswer.create!( # Changed from PlayerAnswer, player
          user: @player,
          question: question,
          answer: Answer.create!(question: question, text: "Incorrect", is_correct: false),
          is_correct: false
        )
      end

      # The service might still unlock "Pionero del Saber" or "Estudiante Dedicado"
      # We are checking that "Maestro de Urgencias" is NOT unlocked.
      unlocked = Achievements::UnlockService.new(@player).call
      assert_not_includes unlocked, @ach_urgencias_expert, "Should NOT unlock 'Maestro de Urgencias' with low accuracy"
      assert_not @player.achievements.exists?(@ach_urgencias_expert.id), "'Maestro de Urgencias' should NOT be associated"
    end

    test "does not unlock 'Maestro de Urgencias' if not enough exams in category" do
      # Only 1 exam in category, but min_exams_in_category is likely 2 or more
      if @ach_urgencias_expert.criteria["min_exams_in_category"].to_i > 1
        exam = Exam.create!(name: "Single High Score Urgencias Exam", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: 90, completed_at: Time.current) # Changed from PlayerExam, player

        question = Question.create!(
          clinical_case: ClinicalCase.create!(name: "Case U-Single-High", category: @urgencias_category, description: "Desc U-Single-High"),
          text: "Question U-Single-High?"
        )
        UserAnswer.create!(user: @player, question: question, answer: Answer.create!(question: question, text: "Correct", is_correct: true), is_correct: true) # Changed from PlayerAnswer, player

        unlocked = Achievements::UnlockService.new(@player).call
        assert_not_includes unlocked, @ach_urgencias_expert, "Should NOT unlock 'Maestro de Urgencias' with insufficient exams in category"
        assert_not @player.achievements.exists?(@ach_urgencias_expert.id), "'Maestro de Urgencias' should NOT be associated"
      else
        # Skip this test if min_exams_in_category is 1, as it wouldn't test the condition properly.
        pass "Skipping test: min_exams_in_category for 'Maestro de Urgencias' is not greater than 1."
      end
    end

    test "does not inflate category accuracy by repeating correct answers on the same question" do
      min_exams_needed = @ach_urgencias_expert.criteria["min_exams_in_category"].to_i

      min_exams_needed.times do |i|
        exam = Exam.create!(name: "Repeat Accuracy Exam #{i + 1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: 80, completed_at: Time.current)
      end

      q_correct = Question.create!(
        clinical_case: ClinicalCase.create!(name: "Case U-Repeat-1", category: @urgencias_category, description: "Desc 1"),
        text: "Repeat Q1?"
      )
      a_correct = Answer.create!(question: q_correct, text: "Correct", is_correct: true)

      q_wrong = Question.create!(
        clinical_case: ClinicalCase.create!(name: "Case U-Repeat-2", category: @urgencias_category, description: "Desc 2"),
        text: "Repeat Q2?"
      )
      a_wrong = Answer.create!(question: q_wrong, text: "Wrong", is_correct: false)

      # Submit 10 correct answers for q_correct and 1 wrong answer for q_wrong.
      # Distinct accuracy is 1/2 = 50% (< 80% threshold), whereas raw rows would be 10/11 = 90.9%.
      10.times do
        UserAnswer.create!(user: @player, question: q_correct, answer: a_correct)
      end
      UserAnswer.create!(user: @player, question: q_wrong, answer: a_wrong)

      unlocked = Achievements::UnlockService.new(@player).call
      assert_not_includes unlocked, @ach_urgencias_expert, "Repeated correct answers on one question should not unlock category accuracy achievement"
      assert_not @player.achievements.exists?(@ach_urgencias_expert.id)
    end

    test "computes category accuracy from the latest attempt per distinct question" do
      min_exams_needed = @ach_urgencias_expert.criteria["min_exams_in_category"].to_i

      min_exams_needed.times do |i|
        exam = Exam.create!(name: "Latest Attempt Exam #{i + 1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: 90, completed_at: Time.current)
      end

      q1 = Question.create!(
        clinical_case: ClinicalCase.create!(name: "Case U-Latest-1", category: @urgencias_category, description: "Desc L1"),
        text: "Latest Q1?"
      )
      a1_wrong = Answer.create!(question: q1, text: "Wrong", is_correct: false)
      a1_correct = Answer.create!(question: q1, text: "Correct", is_correct: true)

      # First attempt wrong, latest attempt correct -> 100% accuracy on distinct questions
      UserAnswer.create!(user: @player, question: q1, answer: a1_wrong, created_at: 10.minutes.ago)
      UserAnswer.create!(user: @player, question: q1, answer: a1_correct, created_at: 1.minute.ago)

      unlocked = Achievements::UnlockService.new(@player).call
      assert_includes unlocked, @ach_urgencias_expert, "Latest correct attempt should count toward category accuracy"
      assert @player.achievements.exists?(@ach_urgencias_expert.id)
    end

    test "does not unlock category accuracy when latest attempt is wrong including same-timestamp tie-break" do
      min_exams_needed = @ach_urgencias_expert.criteria["min_exams_in_category"].to_i

      min_exams_needed.times do |i|
        exam = Exam.create!(name: "Latest Wrong Exam #{i + 1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: 90, completed_at: Time.current)
      end

      q1 = Question.create!(
        clinical_case: ClinicalCase.create!(name: "Case U-Tie-1", category: @urgencias_category, description: "Desc T1"),
        text: "Tie Q1?"
      )
      a1_correct = Answer.create!(question: q1, text: "Correct", is_correct: true)
      a1_wrong = Answer.create!(question: q1, text: "Wrong", is_correct: false)

      timestamp = Time.current.change(usec: 0)
      UserAnswer.create!(user: @player, question: q1, answer: a1_correct, created_at: timestamp)
      UserAnswer.create!(user: @player, question: q1, answer: a1_wrong, created_at: timestamp)

      unlocked = Achievements::UnlockService.new(@player).call
      assert_not_includes unlocked, @ach_urgencias_expert, "Latest wrong attempt (higher id on same timestamp) should govern accuracy"
      assert_not @player.achievements.exists?(@ach_urgencias_expert.id)
    end

    test "does not unlock exams_completed achievements for in_progress or nil-status exams" do
      5.times do |i|
        exam = Exam.create!(name: "In Progress Exam #{i + 1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "in_progress", started_at: Time.current)
      end

      nil_status_exam = Exam.create!(name: "Nil Status Exam", category: @urgencias_category)
      UserExam.create!(user: @player, exam: nil_status_exam, status: nil, started_at: Time.current)

      assert_no_difference "UserAchievement.count" do
        unlocked = Achievements::UnlockService.new(@player).call
        assert_empty unlocked
      end

      assert_not @player.achievements.exists?(@ach_exams_1.id)
      assert_not @player.achievements.exists?(@ach_exams_5.id)
    end

    test "counts only completed exams when user has both completed and in_progress exams" do
      completed_exam = Exam.create!(name: "Completed Exam 1", category: @urgencias_category)
      UserExam.create!(user: @player, exam: completed_exam, status: "completed", score: 85, completed_at: Time.current)

      4.times do |i|
        exam = Exam.create!(name: "Started Only Exam #{i + 1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "in_progress", started_at: Time.current)
      end

      assert_difference "UserAchievement.count", 1 do
        unlocked = Achievements::UnlockService.new(@player).call
        assert_equal [ @ach_exams_1 ], unlocked
      end

      assert @player.achievements.exists?(@ach_exams_1.id)
      assert_not @player.achievements.exists?(@ach_exams_5.id)
    end

    test "does not unlock category_accuracy achievement with in_progress exams" do
      min_exams_needed = @ach_urgencias_expert.criteria["min_exams_in_category"].to_i

      min_exams_needed.times do |i|
        exam = Exam.create!(name: "In Progress Urgencias Exam #{i + 1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "in_progress", started_at: Time.current)
      end

      question = Question.create!(
        clinical_case: ClinicalCase.create!(name: "Case U-InProgress", category: @urgencias_category, description: "Desc IP"),
        text: "In progress Q?"
      )
      answer = Answer.create!(question: question, text: "Correct", is_correct: true)
      UserAnswer.create!(user: @player, question: question, answer: answer, is_correct: true)

      assert_no_difference "UserAchievement.count" do
        unlocked = Achievements::UnlockService.new(@player).call
        assert_empty unlocked
      end

      assert_not @player.achievements.exists?(@ach_urgencias_expert.id)
    end

    test "enforces unique (user_id, achievement_id) at the database level" do
      UserAchievement.create!(user: @player, achievement: @ach_exams_1)

      duplicate = UserAchievement.new(user: @player, achievement: @ach_exams_1)
      assert_raises(ActiveRecord::RecordNotUnique) do
        duplicate.save!(validate: false)
      end

      assert_equal 1, UserAchievement.where(user: @player, achievement: @ach_exams_1).count
    end

    test "handles ActiveRecord::RecordNotUnique cleanly without reporting duplicate as unlocked" do
      5.times do |i|
        exam = Exam.create!(name: "Concurrent Exam #{i + 1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: 90, completed_at: Time.current)
      end

      UserAchievement.expects(:create!).with(user: @player, achievement: @ach_exams_1)
                     .raises(ActiveRecord::RecordNotUnique.new("Duplicate entry"))
      UserAchievement.expects(:create!).with(user: @player, achievement: @ach_exams_5)
                     .returns(true)

      unlocked = Achievements::UnlockService.new(@player).call

      assert_not_includes unlocked, @ach_exams_1
      assert_includes unlocked, @ach_exams_5
    end

    test "handles ActiveRecord::RecordInvalid cleanly without reporting duplicate as unlocked" do
      exam = Exam.create!(name: "Race Validation Exam", category: @urgencias_category)
      UserExam.create!(user: @player, exam: exam, status: "completed", score: 90, completed_at: Time.current)

      invalid_record = UserAchievement.new(user: @player, achievement: @ach_exams_1)
      invalid_record.errors.add(:user_id, "ya ha ganado este logro")
      UserAchievement.stubs(:create!).with(user: @player, achievement: @ach_exams_1)
                     .raises(ActiveRecord::RecordInvalid.new(invalid_record))

      unlocked = Achievements::UnlockService.new(@player).call

      assert_empty unlocked
      assert_not @player.achievements.exists?(@ach_exams_1.id)
    end

    test "executes a constant number of SQL queries as achievement count grows" do
      other_category = Category.create!(name: "Cardiologia Query Test")
      2.times do |i|
        exam = Exam.create!(name: "Urgencias Query Exam #{i + 1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: 50, completed_at: Time.current)
      end
      other_exam = Exam.create!(name: "Cardio Query Exam 1", category: other_category)
      UserExam.create!(user: @player, exam: other_exam, status: "completed", score: 50, completed_at: Time.current)

      q_urg = Question.create!(category: @urgencias_category, text: "Urgencias query Q?")
      a_urg_wrong = Answer.create!(question: q_urg, text: "Wrong", is_correct: false)
      UserAnswer.create!(user: @player, question: q_urg, answer: a_urg_wrong, is_correct: false)

      # Pre-award @ach_exams_1 so neither run unlocks any achievement (isolating read query count)
      UserAchievement.create!(user: @player, achievement: @ach_exams_1)

      Achievement.create!(
        name: "Maestro de Cardiologia Query",
        description: "Precisión 90% en Cardiología",
        criteria: { type: "category_accuracy", category_id: other_category.id, accuracy_threshold: 90, min_exams_in_category: 1 }
      )

      queries_before = capture_sql_queries { Achievements::UnlockService.new(@player).call }

      5.times do |i|
        Achievement.create!(
          name: "Extra Exams Milestone #{i + 1}",
          description: "Complete exams",
          criteria: { type: "exams_completed", count: 20 + i }
        )
        cat = Category.create!(name: "Extra Category #{i + 1}")
        Achievement.create!(
          name: "Extra Category Master #{i + 1}",
          description: "Category accuracy",
          criteria: { type: "category_accuracy", category_id: cat.id, accuracy_threshold: 90, min_exams_in_category: 1 }
        )
      end

      queries_after = capture_sql_queries { Achievements::UnlockService.new(@player).call }

      assert_equal 4, queries_before.size, "Expected 4 batched SQL queries, got:\n#{queries_before.join("\n")}"
      assert_equal queries_before.size, queries_after.size, "SQL query count should stay constant as achievement count grows"
    end

    test "scopes checks by criteria_types and category_ids and short-circuits when empty" do
      other_category = Category.create!(name: "Neurologia Scope Test")
      other_ach = Achievement.create!(
        name: "Maestro de Neurologia Scope",
        description: "Precisión 80% en Neurología",
        criteria: { type: "category_accuracy", category_id: other_category.id, accuracy_threshold: 80, min_exams_in_category: 1 }
      )

      2.times do |i|
        exam = Exam.create!(name: "Urgencias Scope Exam #{i + 1}", category: @urgencias_category)
        UserExam.create!(user: @player, exam: exam, status: "completed", score: 90, completed_at: Time.current)
      end
      other_exam = Exam.create!(name: "Neuro Scope Exam 1", category: other_category)
      UserExam.create!(user: @player, exam: other_exam, status: "completed", score: 90, completed_at: Time.current)

      q_urg = Question.create!(
        clinical_case: ClinicalCase.create!(name: "Case Scope Urg", category: @urgencias_category, description: "Desc"),
        text: "Scope Urg Q?"
      )
      a_urg = Answer.create!(question: q_urg, text: "Correct", is_correct: true)
      UserAnswer.create!(user: @player, question: q_urg, answer: a_urg, is_correct: true)

      q_neuro = Question.create!(category: other_category, text: "Scope Neuro Q?")
      a_neuro = Answer.create!(question: q_neuro, text: "Correct", is_correct: true)
      UserAnswer.create!(user: @player, question: q_neuro, answer: a_neuro, is_correct: true)

      empty_queries = capture_sql_queries do
        unlocked_empty = Achievements::UnlockService.new(
          @player,
          criteria_types: [ "category_accuracy" ],
          category_ids: []
        ).call
        assert_empty unlocked_empty
      end
      assert_equal 0, empty_queries.size, "Empty category_ids for category_accuracy should short-circuit with 0 queries"

      unlocked = nil
      scoped_queries = capture_sql_queries do
        unlocked = Achievements::UnlockService.new(
          @player,
          criteria_types: [ "category_accuracy" ],
          category_ids: [ @urgencias_category.id ]
        ).call
      end

      assert_equal [ @ach_urgencias_expert ], unlocked
      assert_not @player.achievements.exists?(@ach_exams_1.id), "Should skip exams_completed when scoped to category_accuracy"
      assert_not @player.achievements.exists?(other_ach.id), "Should skip unrelated categories"
      assert scoped_queries.none? { |sql| sql.include?("SELECT COUNT(*) FROM `user_exams`") },
             "Should not query total completed exams when exams_completed is filtered out"
    end

    test "handles standalone questions and skips ROW_NUMBER window scan when min_exams_in_category is not met" do
      standalone_category = Category.create!(name: "Pediatria Standalone Test")
      standalone_ach = Achievement.create!(
        name: "Maestro de Pediatria Standalone",
        description: "Precisión 80% en Pediatría",
        criteria: { type: "category_accuracy", category_id: standalone_category.id, accuracy_threshold: 80, min_exams_in_category: 2 }
      )

      exam_1 = Exam.create!(name: "Pediatria Exam 1", category: standalone_category)
      UserExam.create!(user: @player, exam: exam_1, status: "completed", score: 90, completed_at: Time.current)

      q_standalone = Question.create!(category: standalone_category, text: "Standalone Pediatria Q?")
      a_correct = Answer.create!(question: q_standalone, text: "Correct", is_correct: true)
      UserAnswer.create!(user: @player, question: q_standalone, answer: a_correct, is_correct: true)

      queries_insufficient = capture_sql_queries do
        unlocked = Achievements::UnlockService.new(
          @player,
          criteria_types: [ "category_accuracy" ],
          category_ids: [ standalone_category.id ]
        ).call
        assert_empty unlocked
      end
      assert queries_insufficient.none? { |sql| sql.include?("ROW_NUMBER()") },
             "Should skip ROW_NUMBER() window scan when no category meets min_exams_in_category"

      exam_2 = Exam.create!(name: "Pediatria Exam 2", category: standalone_category)
      UserExam.create!(user: @player, exam: exam_2, status: "completed", score: 90, completed_at: Time.current)

      unlocked = Achievements::UnlockService.new(
        @player,
        criteria_types: [ "category_accuracy" ],
        category_ids: [ standalone_category.id ]
      ).call
      assert_equal [ standalone_ach ], unlocked
    end

    private

    def capture_sql_queries(&block)
      queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]
        next if payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE SAVEPOINT)/i)

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        ActiveRecord::Base.uncached(&block)
      end

      queries
    end
  end
end
