require "test_helper"

class AiJobsReliabilityTest < ActiveJob::TestCase
  fixtures :users, :categories

  setup do
    @user = users(:player_one)
    @admin = users(:admin)
  end

  test "repeated delivery of flashcards job executes once and does not duplicate cards" do
    job = AiJob.create!(user: @user, kind: "generate_flashcards", status: "queued",
                        input_payload: { "topic" => "Urgencias", "count" => 1, "difficulty" => "medio", "save" => true })
    GenerativeAiService.expects(:generate_flashcards).once
      .returns([ { "front" => "Pregunta", "back" => "Respuesta" } ])

    AiGenerateFlashcardsJob.perform_now(job.id)
    AiGenerateFlashcardsJob.perform_now(job.id)

    assert_equal "completed", job.reload.status
    assert_equal 1, @user.user_flashcards.count
  end

  test "commit boundary failure rolls back flashcards and leaves job unfinished" do
    job = AiJob.create!(user: @user, kind: "generate_flashcards", status: "queued",
                        input_payload: { "topic" => "Urgencias", "count" => 1, "save" => true })
    GenerativeAiService.stubs(:generate_flashcards)
      .returns([ { "front" => "Pregunta", "back" => "Respuesta" } ])
    AiJob.any_instance.stubs(:mark_completed!).raises(RuntimeError, "interrupcion al confirmar")

    AiGenerateFlashcardsJob.perform_now(job.id)

    assert_equal 0, @user.user_flashcards.count
    assert_not_equal "completed", job.reload.status
  end

  test "a queued job cannot be executed by a different job class" do
    job = AiJob.create!(user: @admin, kind: "generate_question", status: "queued",
                        input_payload: { "prompt" => "Pregunta" })
    GenerativeAiService.expects(:generate_flashcards).never
    GenerativeAiService.expects(:generate_question).never

    AiGenerateFlashcardsJob.perform_now(job.id)

    assert_equal "failed", job.reload.status
    assert_equal 403, job.error_status
  end

  test "demoted admin queued job does not run at execution time" do
    @admin.update!(role: :player)
    job = AiJob.create!(user: @admin, kind: "generate_clinical_case", status: "queued",
                        input_payload: { "prompt" => "Caso" })
    GenerativeAiService.expects(:generate_clinical_case).never

    AiGenerateClinicalCaseJob.perform_now(job.id)

    assert_equal "failed", job.reload.status
    assert_equal 403, job.error_status
  end

  test "repeated delivery of bulk exam job does not duplicate exams" do
    job = AiJob.create!(user: @admin, kind: "bulk_create_exam", status: "queued",
                        input_payload: { "category_id" => categories(:one).id })
    job.source_file.attach(io: StringIO.new("%PDF-1.4\n%%EOF\n"), filename: "exam.pdf",
                           content_type: "application/pdf")
    parsed = {
      "exam_name" => "Examen",
      "standalone_questions" => [ {
        "key_ref" => "1", "text" => "Pregunta?",
        "answers" => [ { "text" => "A" }, { "text" => "B" } ],
        "suggested_letters" => [ "A" ]
      } ]
    }
    GenerativeAiService.expects(:parse_pdf_to_exam).once.returns(parsed)

    assert_difference("Exam.count", 1) do
      AiBulkCreateExamJob.perform_now(job.id)
      AiBulkCreateExamJob.perform_now(job.id)
    end
    assert_equal "completed", job.reload.status
  end

  test "commit boundary failure in bulk exam rolls back created exam" do
    job = AiJob.create!(user: @admin, kind: "bulk_create_exam", status: "queued",
                        input_payload: { "category_id" => categories(:one).id })
    job.source_file.attach(io: StringIO.new("%PDF-1.4\n%%EOF\n"), filename: "exam.pdf",
                           content_type: "application/pdf")
    parsed = {
      "exam_name" => "Examen",
      "standalone_questions" => [ {
        "key_ref" => "1", "text" => "Pregunta?",
        "answers" => [ { "text" => "A" }, { "text" => "B" } ]
      } ]
    }
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(parsed)
    AiJob.any_instance.stubs(:mark_completed!).raises(RuntimeError, "interrupcion al confirmar")

    assert_no_difference("Exam.count") do
      AiBulkCreateExamJob.perform_now(job.id)
    end
    assert_not_equal "completed", job.reload.status
  end

  test "prompt job marks failed with 503 on NotConfigured" do
    job = AiJob.create!(user: @admin, kind: "generate_question", status: "queued",
                        input_payload: { "prompt" => "Pregunta" })
    GenerativeAiService.stubs(:generate_question).raises(GenerativeAiService::NotConfigured, "IA no configurada")

    AiGenerateQuestionJob.perform_now(job.id)

    assert_equal "failed", job.reload.status
    assert_equal 503, job.error_status
    assert_equal "IA no configurada", job.error_message
  end

  test "prompt job marks failed with 422 on ParseFailed" do
    job = AiJob.create!(user: @admin, kind: "generate_clinical_case", status: "queued",
                        input_payload: { "prompt" => "Caso clinico" })
    GenerativeAiService.stubs(:generate_clinical_case).raises(GenerativeAiService::ParseFailed, "Respuesta invalida")

    AiGenerateClinicalCaseJob.perform_now(job.id)

    assert_equal "failed", job.reload.status
    assert_equal 422, job.error_status
    assert_equal "Respuesta invalida", job.error_message
  end

  test "prompt job marks failed with 422 and logs class name on StandardError" do
    question_job = AiJob.create!(user: @admin, kind: "generate_question", status: "queued",
                                 input_payload: { "prompt" => "Pregunta" })
    case_job = AiJob.create!(user: @admin, kind: "generate_clinical_case", status: "queued",
                             input_payload: { "prompt" => "Caso" })
    GenerativeAiService.stubs(:generate_question).raises(RuntimeError, "fallo inesperado")
    GenerativeAiService.stubs(:generate_clinical_case).raises(RuntimeError, "fallo inesperado")
    Rails.logger.expects(:error).with("AiGenerateQuestionJob(#{question_job.id}) failed (RuntimeError)")
    Rails.logger.expects(:error).with("AiGenerateClinicalCaseJob(#{case_job.id}) failed (RuntimeError)")

    AiGenerateQuestionJob.perform_now(question_job.id)
    AiGenerateClinicalCaseJob.perform_now(case_job.id)

    [ question_job, case_job ].each do |job|
      assert_equal "failed", job.reload.status
      assert_equal 422, job.error_status
      assert_equal GenerativeAiService::GENERATION_ERROR_MESSAGE, job.error_message
    end
  end
end
