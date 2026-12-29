require "test_helper"

class PlayerTest < ActiveSupport::TestCase
  fixtures :users, :categories
  # Associations - testing User with role: player
  test "should have many user_answers" do
    player = User.new(role: :player, email: "test@example.com", facebook_id: "fb_test")
    assert_respond_to player, :user_answers
  end

  test "should have many practiced_questions through user_answers" do
    player = User.new(role: :player, email: "test@example.com", facebook_id: "fb_test")
    assert_respond_to player, :practiced_questions
  end

  test "should have many answers (chosen by user) through user_answers" do
    player = User.new(role: :player, email: "test@example.com", facebook_id: "fb_test")
    assert_respond_to player, :answers # These are the Answer records chosen in UserAnswers
  end

  test "should have many user_exams" do
    player = User.new(role: :player, email: "test@example.com", facebook_id: "fb_test")
    assert_respond_to player, :user_exams
  end

  test "should have many taken_exams through user_exams" do
    player = User.new(role: :player, email: "test@example.com", facebook_id: "fb_test")
    assert_respond_to player, :taken_exams
  end

  # Validations
  setup do
    # For uniqueness validation of facebook_id
    # users(:player_one) has facebook_id "fb_player_fixture_one_unique_id"
    User.find_or_create_by!(facebook_id: users(:player_one).facebook_id) do |p_setup|
      p_setup.name = users(:player_one).name
      p_setup.email = users(:player_one).email
      p_setup.role = :player
    end
  end

  test "facebook_id should be unique if present" do
    existing_fb_id = users(:player_one).facebook_id # This was created in setup
    player = User.new(facebook_id: existing_fb_id, email: "different@example.com", role: :player)
    assert_not player.valid?, "User facebook_id should be unique"
    assert_includes player.errors[:facebook_id], "has already been taken"
  end

  test "email should allow valid formats" do
    player_valid_email = User.new(facebook_id: "fb_email_test_#{SecureRandom.hex(3)}", role: :player)

    valid_emails = [ "user@example.com", "USER@example.com", "a.user.name@subdomain.example.co.uk" ]
    valid_emails.each do |email|
      player_valid_email.email = email
      assert player_valid_email.valid?, "#{email.inspect} should be a valid email. Errors: #{player_valid_email.errors.full_messages.join(", ")}"
    end

    invalid_emails = [ "user@example", "user_at_example.com", "user@.com" ]
    invalid_emails.each do |email|
      player_valid_email.email = email
      assert_not player_valid_email.valid?, "#{player_valid_email.email.inspect} should be an invalid email format."
      assert_includes player_valid_email.errors[:email], "is invalid"
    end
  end

  test "name can be nil (schema allows, no model validation)" do
    player = User.new(facebook_id: "fb_nil_name_test_#{SecureRandom.hex(4)}", email: "test@example.com", role: :player)
    assert player.valid?, "User should be valid with a nil name. Errors: #{player.errors.full_messages.join(", ")}"
    assert player.save
    assert_nil player.reload.name
  end

  # General setup for instance method tests
  # This setup is more specific to instance method tests rather than a global one.
  def setup_for_instance_methods
    @player_for_methods = User.create!(facebook_id: "fb_methods_test_#{SecureRandom.hex(4)}", email: "methods@example.com", role: :player)

    @category = categories(:one)
    @clinical_case = ClinicalCase.find_or_create_by!(name: "CC for Player Methods", category: @category, description: "d")

    @q1_methods = Question.find_or_create_by!(text: "Q1 Player Methods", clinical_case: @clinical_case)
    @q2_methods = Question.find_or_create_by!(text: "Q2 Player Methods", clinical_case: @clinical_case)
    @q3_methods = Question.find_or_create_by!(text: "Q3 Player Methods", clinical_case: @clinical_case)


    @ans_q1_correct = Answer.find_or_create_by!(question: @q1_methods, text: "Ans Q1 Correct", is_correct: true)
    @ans_q1_incorrect = Answer.find_or_create_by!(question: @q1_methods, text: "Ans Q1 Incorrect", is_correct: false)
    @ans_q2_correct = Answer.find_or_create_by!(question: @q2_methods, text: "Ans Q2 Correct", is_correct: true)
    @ans_q2_incorrect = Answer.find_or_create_by!(question: @q2_methods, text: "Ans Q2 Incorrect", is_correct: false)
    @ans_q3_correct = Answer.find_or_create_by!(question: @q3_methods, text: "Ans Q3 Correct", is_correct: true)
  end

  # Instance Methods
  test "#stats returns correct statistics hash" do
    setup_for_instance_methods
    # Create UserAnswers for @player_for_methods
    # Correct answer for Q1
    UserAnswer.create!(user: @player_for_methods, question: @q1_methods, answer: @ans_q1_correct, time_taken: 10)
    # Incorrect answer for Q2
    UserAnswer.create!(user: @player_for_methods, question: @q2_methods, answer: @ans_q2_incorrect, time_taken: 20)
    # Correct answer for Q3
    UserAnswer.create!(user: @player_for_methods, question: @q3_methods, answer: @ans_q3_correct, time_taken: 15)
    @player_for_methods.reload

    stats = @player_for_methods.stats
    assert_kind_of Hash, stats
    assert_equal 3, stats[:total_answers], "Total answers count in stats is wrong"
    assert_equal 2, stats[:correct_answers], "Correct answers count in stats is wrong"
    assert_equal 1, stats[:incorrect_answers], "Incorrect answers count in stats is wrong"
    assert_equal ((2.0/3.0) * 100).round(2), stats[:accuracy_percentage], "Accuracy percentage in stats is wrong"
    assert_equal 3, stats[:questions_answered], "Distinct questions answered count in stats is wrong"
    assert_equal 1, stats[:cases_solved], "Distinct clinical cases solved count in stats is wrong"
    assert_not_nil stats[:last_activity], "Last activity should be populated in stats"
  end

  test "#stats returns zero/nil for a user with no answers" do
    new_player_no_activity = User.create!(facebook_id: "fb_stats_no_activity_#{SecureRandom.hex(4)}", email: "noactivity@example.com", role: :player)
    stats = new_player_no_activity.stats
    assert_equal 0, stats[:total_answers]
    assert_equal 0, stats[:correct_answers]
    assert_equal 0, stats[:incorrect_answers]
    assert_equal 0, stats[:accuracy_percentage]
    assert_equal 0, stats[:questions_answered]
    assert_equal 0, stats[:cases_solved]
    assert_nil stats[:last_activity]
  end

  test "#calculate_accuracy returns correct percentage" do
    setup_for_instance_methods
    UserAnswer.create!(user: @player_for_methods, question: @q1_methods, answer: @ans_q1_correct) # Correct
    UserAnswer.create!(user: @player_for_methods, question: @q2_methods, answer: @ans_q2_incorrect) # Incorrect
    @player_for_methods.reload

    assert_equal 2, @player_for_methods.user_answers.count
    assert_equal 1, @player_for_methods.user_answers.correct.count
    assert_equal 50.0, @player_for_methods.calculate_accuracy
  end

  test "#calculate_accuracy returns 0 if no answers" do
    new_player_no_accuracy = User.create!(facebook_id: "fb_calc_acc_no_ans_#{SecureRandom.hex(4)}", email: "noacc@example.com", role: :player)
    assert_equal 0, new_player_no_accuracy.calculate_accuracy
  end

  test "#stats preserves Time type for last_activity, handles nullable is_correct, and supports include_progress_by_specialty: false" do
    setup_for_instance_methods
    standalone_cat = Category.create!(name: "Standalone Stats #{SecureRandom.hex(3)}")
    standalone_q = Question.create!(text: "Standalone Q", category: standalone_cat)
    standalone_right = standalone_q.answers.create!(text: "Right", is_correct: true)

    ua1 = UserAnswer.create!(user: @player_for_methods, question: @q1_methods, answer: @ans_q1_correct)
    ua2 = UserAnswer.create!(user: @player_for_methods, question: @q2_methods, answer: @ans_q2_incorrect)
    ua3 = UserAnswer.create!(user: @player_for_methods, question: standalone_q, answer: standalone_right)
    # Simula una fila historica con is_correct = NULL: no debe contarse en correct ni en incorrect.
    ua_null = UserAnswer.create!(user: @player_for_methods, question: @q3_methods, answer: @ans_q3_correct)
    ua_null.update_column(:is_correct, nil)

    full_stats = @player_for_methods.stats
    assert_equal 4, full_stats[:total_answers]
    assert_equal 2, full_stats[:correct_answers]
    assert_equal 1, full_stats[:incorrect_answers]
    assert_equal 50.0, full_stats[:accuracy_percentage]
    assert_equal 4, full_stats[:questions_answered]
    assert_equal 1, full_stats[:cases_solved]
    assert_kind_of Time, full_stats[:last_activity]
    assert_in_delta [ ua1, ua2, ua3, ua_null ].map(&:created_at).max.to_f, full_stats[:last_activity].to_f, 0.01
    assert_equal 2, full_stats[:progress_by_specialty].size

    queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
      next if payload[:name] == "SCHEMA"
      queries << payload[:sql]
    end
    begin
      compact_stats = @player_for_methods.stats(include_progress_by_specialty: false)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_not compact_stats.key?(:progress_by_specialty)
    assert_equal full_stats.except(:progress_by_specialty), compact_stats
    assert_equal 1, queries.size, "stats(include_progress_by_specialty: false) must execute a single SQL query"
  end

  test "#stats and #progress_by_specialty with zero answers skip Question count query" do
    empty_player = User.create!(facebook_id: "fb_empty_#{SecureRandom.hex(4)}", email: "empty_stats@example.com", role: :player)

    queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
      next if payload[:name] == "SCHEMA"
      queries << payload[:sql]
    end
    begin
      stats = empty_player.stats
      direct_progress = empty_player.progress_by_specialty
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_equal [], stats[:progress_by_specialty]
    assert_equal [], direct_progress
    assert_nil stats[:last_activity]
    assert_equal 0, stats[:accuracy_percentage]
    assert_not queries.any? { |sql| sql.include?("`questions`.`status`") },
               "Zero-answer user must not run the grouped Question visible_counts_by_category query"
  end

  test "#progress_by_specialty breaks equal created_at ties by id DESC, excludes nil effective category, and clamps progress" do
    player = User.create!(facebook_id: "fb_tie_#{SecureRandom.hex(4)}", email: "tie_stats@example.com", role: :player)
    cat_a = Category.create!(name: "Cat Tie A #{SecureRandom.hex(3)}")
    cat_b = Category.create!(name: "Cat Tie B #{SecureRandom.hex(3)}")

    cc_a = ClinicalCase.create!(name: "CC Tie A", description: "desc", category: cat_a)
    q_case = Question.create!(text: "Case Q", clinical_case: cc_a)
    q_case_right = q_case.answers.create!(text: "Right", is_correct: true)
    q_case_wrong = q_case.answers.create!(text: "Wrong", is_correct: false)

    q_standalone = Question.create!(text: "Standalone Q", category: cat_a)
    q_standalone_right = q_standalone.answers.create!(text: "Right", is_correct: true)

    # Mismo created_at: el ultimo intento por id DESC es el correcto.
    same_time = Time.current.change(usec: 0)
    ua_first = UserAnswer.create!(user: player, question: q_case, answer: q_case_wrong)
    ua_second = UserAnswer.create!(user: player, question: q_case, answer: q_case_right)
    UserAnswer.where(id: [ ua_first.id, ua_second.id ]).update_all(created_at: same_time)

    UserAnswer.create!(user: player, question: q_standalone, answer: q_standalone_right)

    # Pregunta en cat_b cuya unica pregunta pasa a status :rejected (total_questions = 0 => progress = 0.0)
    q_unpublished = Question.create!(text: "Unpublished Q", category: cat_b)
    q_unpub_right = q_unpublished.answers.create!(text: "Right", is_correct: true)
    UserAnswer.create!(user: player, question: q_unpublished, answer: q_unpub_right)
    q_unpublished.update_column(:status, Question.statuses[:rejected])

    # Pregunta sin categoria efectiva (huerfana en BD): debe excluirse de progress_by_specialty.
    q_no_cat = Question.create!(text: "Orphan Q", category: cat_a)
    q_no_cat_right = q_no_cat.answers.create!(text: "Right", is_correct: true)
    UserAnswer.create!(user: player, question: q_no_cat, answer: q_no_cat_right)
    q_no_cat.update_column(:category_id, nil)

    # Ocultar q_standalone tras responder para probar clamp en 100.0 (answered=2 > total_questions=1).
    q_standalone.update_column(:status, Question.statuses[:pending])

    progress = player.progress_by_specialty
    assert_equal [ cat_a.id, cat_b.id ], progress.map { |entry| entry[:category_id] }

    entry_a = progress.first
    assert_equal cat_a.name, entry_a[:name]
    assert_equal 2, entry_a[:answered]
    assert_equal 2, entry_a[:correct]
    assert_equal 1, entry_a[:total_questions]
    assert_equal 100.0, entry_a[:accuracy]
    assert_equal 100.0, entry_a[:progress]

    entry_b = progress.second
    assert_equal cat_b.name, entry_b[:name]
    assert_equal 1, entry_b[:answered]
    assert_equal 1, entry_b[:correct]
    assert_equal 0, entry_b[:total_questions]
    assert_equal 100.0, entry_b[:accuracy]
    assert_equal 0.0, entry_b[:progress]
  end

  test "#calculate_accuracy runs a single SQL query" do
    setup_for_instance_methods
    UserAnswer.create!(user: @player_for_methods, question: @q1_methods, answer: @ans_q1_correct)
    UserAnswer.create!(user: @player_for_methods, question: @q2_methods, answer: @ans_q2_incorrect)

    queries = 0
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
      next if payload[:name] == "SCHEMA"
      queries += 1
    end
    begin
      accuracy = @player_for_methods.calculate_accuracy
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_equal 50.0, accuracy
    assert_equal 1, queries, "calculate_accuracy must execute a single SQL query"
  end

  # General validity test
  test "user with role player should be valid with email and optional facebook_id/name" do
    player = User.new(facebook_id: "fb_general_validity_#{SecureRandom.hex(4)}", email: "validity@example.com", role: :player)
    assert player.valid?, "User with facebook_id and email should be valid. Errors: #{player.errors.full_messages.join(", ")}"

    player.name = "New Player For Validity"
    assert player.valid?, "User with all optional fields should also be valid. Errors: #{player.errors.full_messages.join(", ")}"
  end
end
