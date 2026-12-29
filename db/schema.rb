# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_29_000001) do
  create_table "achievements", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "name"
    t.text "description"
    t.json "criteria"
    t.string "icon_url"
    t.integer "points"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "active_storage_attachments", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "ai_settings", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "singleton", default: 1, null: false
    t.string "provider"
    t.string "base_url"
    t.string "model"
    t.text "api_key"
    t.bigint "updated_by_id"
    t.text "last_changed_fields"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["singleton"], name: "index_ai_settings_on_singleton", unique: true
  end

  create_table "answers", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "text"
    t.text "description"
    t.boolean "is_correct"
    t.bigint "question_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "suggested_correct", default: false, null: false
    t.index ["question_id"], name: "index_answers_on_question_id"
  end

  create_table "articles", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "title"
    t.text "content"
    t.bigint "topic_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["topic_id"], name: "index_articles_on_topic_id"
  end

  create_table "categories", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "description"
  end

  create_table "clinical_cases", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "category_id", null: false
    t.text "description"
    t.string "name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "status", default: 0
    t.bigint "user_id"
    t.string "tags"
    t.text "moderation_notes"
    t.text "rejection_reason"
    t.integer "source_case_number"
    t.index ["category_id"], name: "index_clinical_cases_on_category_id"
    t.index ["source_case_number"], name: "index_clinical_cases_on_source_case_number", unique: true
    t.index ["status"], name: "index_clinical_cases_on_status"
    t.index ["user_id"], name: "index_clinical_cases_on_user_id"
  end

  create_table "coupons", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "code"
    t.datetime "expiration_date"
    t.text "description"
    t.string "coupon_type"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "stripe_promotion_code_id"
    t.string "stripe_coupon_id"
    t.decimal "percent_off", precision: 5, scale: 2
    t.integer "amount_off_cents"
  end

  create_table "exam_questions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "exam_id", null: false
    t.bigint "question_id", null: false
    t.integer "position"
    t.integer "points"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["exam_id", "question_id"], name: "index_exam_questions_on_exam_id_and_question_id", unique: true
    t.index ["exam_id"], name: "index_exam_questions_on_exam_id"
    t.index ["question_id"], name: "index_exam_questions_on_question_id"
  end

  create_table "exams", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "name"
    t.text "description"
    t.integer "time_limit"
    t.integer "passing_score"
    t.boolean "active", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "category_id", null: false
    t.index ["category_id"], name: "index_exams_on_category_id"
  end

  create_table "flashcards", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.text "front"
    t.text "back"
    t.bigint "category_id"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "status"
    t.string "tags"
    t.index ["category_id"], name: "index_flashcards_on_category_id"
    t.index ["user_id"], name: "index_flashcards_on_user_id"
  end

  create_table "messages", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "sender_id", null: false
    t.integer "receiver_id", null: false
    t.text "content"
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["receiver_id"], name: "index_messages_on_receiver_id"
    t.index ["sender_id"], name: "index_messages_on_sender_id"
  end

  create_table "password_reset_tokens", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "token_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "email"
    t.index ["token_digest"], name: "index_password_reset_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_password_reset_tokens_on_user_id"
  end

  create_table "questions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.text "text"
    t.bigint "clinical_case_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "category_id"
    t.boolean "needs_review", default: false, null: false
    t.text "key_suggestion_justification"
    t.boolean "key_confirmation_required", default: false, null: false
    t.integer "source_question_number"
    t.integer "status", default: 1, null: false
    t.bigint "user_id"
    t.text "rejection_reason"
    t.index ["category_id"], name: "index_questions_on_category_id"
    t.index ["clinical_case_id", "source_question_number"], name: "index_questions_on_clinical_case_id_and_source_question_number", unique: true
    t.index ["clinical_case_id"], name: "index_questions_on_clinical_case_id"
    t.index ["user_id"], name: "index_questions_on_user_id"
  end

  create_table "specialist_applications", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "invitation_id"
    t.integer "status", default: 0, null: false
    t.text "rejection_reason"
    t.bigint "reviewed_by_id"
    t.datetime "reviewed_at"
    t.text "ciphertext_cedula", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "approved_by_id"
    t.datetime "approved_at"
    t.virtual "approved_user_id", type: :bigint, as: "if((`status` = 1),`user_id`,NULL)", stored: true
    t.virtual "pending_user_id", type: :bigint, as: "if((`status` = 0),`user_id`,NULL)", stored: true
    t.index ["approved_by_id"], name: "index_specialist_applications_on_approved_by_id"
    t.index ["approved_user_id"], name: "index_specialist_applications_on_approved_user_id", unique: true
    t.index ["invitation_id"], name: "index_specialist_applications_on_invitation_id"
    t.index ["pending_user_id"], name: "index_specialist_applications_on_pending_user_id", unique: true
    t.index ["status"], name: "index_specialist_applications_on_status"
    t.index ["user_id"], name: "index_specialist_applications_on_user_id"
  end

  create_table "specialist_invitations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "token_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.bigint "created_by_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id", "created_at"], name: "index_specialist_invitations_on_created_by_id_and_created_at"
    t.index ["token_digest"], name: "index_specialist_invitations_on_token_digest", unique: true
  end

  create_table "specialist_profiles", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "specialty"
    t.text "bio"
    t.integer "enarm_score"
    t.boolean "is_verified", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_specialist_profiles_on_user_id"
  end

  create_table "subscriptions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "plan", null: false
    t.string "stripe_customer_id"
    t.string "stripe_subscription_id"
    t.string "status", default: "incomplete", null: false
    t.boolean "cancel_at_period_end", default: false, null: false
    t.datetime "current_period_end"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["stripe_subscription_id"], name: "index_subscriptions_on_stripe_subscription_id", unique: true
    t.index ["user_id"], name: "index_subscriptions_on_user_id"
  end

  create_table "topics", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "title"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "user_achievements", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "achievement_id", null: false
    t.datetime "achieved_at"
    t.json "progress"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["achievement_id"], name: "index_user_achievements_on_achievement_id"
    t.index ["user_id", "achievement_id"], name: "index_user_achievements_on_user_id_and_achievement_id", unique: true
    t.index ["user_id"], name: "index_user_achievements_on_user_id"
  end

  create_table "user_answers", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "question_id", null: false
    t.bigint "answer_id", null: false
    t.boolean "is_correct"
    t.integer "time_taken"
    t.string "mode", default: "practice"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["answer_id"], name: "index_user_answers_on_answer_id"
    t.index ["is_correct", "user_id", "question_id"], name: "index_user_answers_on_correct_user_question"
    t.index ["question_id"], name: "index_user_answers_on_question_id"
    t.index ["user_id", "question_id", "created_at"], name: "index_user_answers_on_user_id_and_question_id_and_created_at"
    t.index ["user_id"], name: "index_user_answers_on_user_id"
  end

  create_table "user_coupons", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "coupon_id", null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "reserved_at"
    t.string "reservation_token"
    t.string "stripe_checkout_session_id"
    t.datetime "payment_pending_at"
    t.text "checkout_params"
    t.index ["coupon_id"], name: "index_user_coupons_on_coupon_id"
    t.index ["user_id", "coupon_id"], name: "index_user_coupons_on_user_and_coupon_unique", unique: true
    t.index ["user_id"], name: "index_user_coupons_on_user_id"
  end

  create_table "user_exam_answers", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_exam_id", null: false
    t.bigint "exam_question_id", null: false
    t.bigint "answer_id", null: false
    t.boolean "is_correct"
    t.integer "points_earned"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["answer_id"], name: "index_user_exam_answers_on_answer_id"
    t.index ["exam_question_id"], name: "index_user_exam_answers_on_exam_question_id"
    t.index ["user_exam_id", "exam_question_id"], name: "index_player_exam_question_unique", unique: true
    t.index ["user_exam_id"], name: "index_user_exam_answers_on_user_exam_id"
  end

  create_table "user_exams", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "exam_id", null: false
    t.datetime "started_at"
    t.datetime "completed_at"
    t.integer "score"
    t.string "status"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["exam_id"], name: "index_user_exams_on_exam_id"
    t.index ["user_id", "status", "exam_id"], name: "index_user_exams_on_user_id_and_status_and_exam_id"
    t.index ["user_id"], name: "index_user_exams_on_user_id"
  end

  create_table "user_flashcards", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "flashcard_id", null: false
    t.datetime "next_review"
    t.integer "interval", default: 0
    t.float "ease_factor", default: 2.5
    t.integer "repetitions", default: 0
    t.string "status", default: "new"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["flashcard_id"], name: "index_user_flashcards_on_flashcard_id"
    t.index ["user_id", "flashcard_id"], name: "index_user_flashcards_on_user_id_and_flashcard_id", unique: true
    t.index ["user_id"], name: "index_user_flashcards_on_user_id"
  end

  create_table "users", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "email"
    t.string "facebook_id"
    t.string "name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "password_digest"
    t.string "google_id"
    t.string "username"
    t.integer "role", default: 0
    t.json "preferences"
    t.datetime "email_verified_at"
    t.datetime "username_changed_at"
    t.integer "token_version", default: 0, null: false
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["facebook_id"], name: "index_users_on_facebook_id", unique: true
    t.index ["google_id"], name: "index_users_on_google_id", unique: true
    t.index ["username"], name: "index_users_on_username", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "answers", "questions"
  add_foreign_key "articles", "topics"
  add_foreign_key "clinical_cases", "categories"
  add_foreign_key "clinical_cases", "users"
  add_foreign_key "exam_questions", "exams"
  add_foreign_key "exam_questions", "questions"
  add_foreign_key "exams", "categories"
  add_foreign_key "flashcards", "categories"
  add_foreign_key "flashcards", "users"
  add_foreign_key "password_reset_tokens", "users"
  add_foreign_key "questions", "categories"
  add_foreign_key "questions", "clinical_cases"
  add_foreign_key "specialist_profiles", "users"
  add_foreign_key "subscriptions", "users"
  add_foreign_key "user_achievements", "achievements"
  add_foreign_key "user_achievements", "users"
  add_foreign_key "user_answers", "answers"
  add_foreign_key "user_answers", "questions"
  add_foreign_key "user_answers", "users"
  add_foreign_key "user_coupons", "coupons"
  add_foreign_key "user_coupons", "users"
  add_foreign_key "user_exam_answers", "answers"
  add_foreign_key "user_exam_answers", "exam_questions"
  add_foreign_key "user_exam_answers", "user_exams"
  add_foreign_key "user_exams", "exams"
  add_foreign_key "user_exams", "users"
  add_foreign_key "user_flashcards", "flashcards"
  add_foreign_key "user_flashcards", "users"
end
