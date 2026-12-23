# PDF Answer Key Import (#164) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the PDF importer read the document's answer key and mark exactly the key-confirmed answer(s) correct per question, flagging questions with missing/ambiguous keys for human review instead of guessing.

**Architecture:** Two existing stages change — the Gemini prompt (`GenerativeAiService.parse_pdf_to_exam`) must request `is_correct` plus a per-question `key_status`, and `AiController#bulk_create_exam` must persist the result. A dependency-free `AnswerKeyResolver` is the single fail-safe decision point; a new boolean `questions.needs_review` records unresolved questions.

**Tech Stack:** Rails 8.1 / Ruby 3.3.6, MySQL 8, Minitest + Mocha + WebMock, `gemini-ai` gem, ActiveRecord migrations, Rubocop.

## Global Constraints

- Branch from `origin/main` (`1ab2fd2`); never merge. Reviewer `wC:p4`, max 2 rounds, **before** opening the PR.
- Max **12 code files** per PR, counted with `git diff --name-only origin/main...HEAD | grep -vE '\.md$|^docs/' | wc -l` (docs excluded; tests/migrations/.env.example/Gemfile.lock count).
- **Synthetic fixtures only**: no real PDF content, exam content, API keys, tokens or personal data in the repo, commits, issues or PRs.
- No backfill of already-imported production questions (issue #164 checkbox 3 and #218 are separate work).
- `UserAnswer` copies `answer.is_correct?` at answer time; scoring code must not be touched.
- Prompt changes must keep the existing `[IMAGEN: descripción detallada de la imagen]` rule unchanged.
- Test commands require `RBENV_VERSION=3.3.6 DATABASE_HOST=127.0.0.1 DATABASE_PORT=13307 DATABASE_USER=root DATABASE_PASSWORD=password RAILS_ENV=test`. Pre-commit hook runs the full CI suite, so commits need the same env.
- `git diff --check` and `bin/rubocop` must be clean.

## File Structure

| File | Responsibility |
|---|---|
| `db/migrate/20261221000001_add_needs_review_to_questions.rb` (create) | Add `needs_review` boolean |
| `db/schema.rb` (modify) | Regenerated schema (version + column) |
| `app/services/answer_key_resolver.rb` (create) | Fail-safe decision: found vs needs_review |
| `test/services/answer_key_resolver_test.rb` (create) | Unit tests for all resolver branches |
| `app/services/generative_ai_service.rb` (modify: `parse_pdf_to_exam`, lines 57–92) | Prompt asks for the key |
| `test/services/generative_ai_service_test.rb` (modify: append 1 test) | Prompt contract test |
| `app/controllers/ai_controller.rb` (modify: `bulk_create_exam`, lines 20–99 + private helpers) | Persist flags, `needs_review`, warnings |
| `test/controllers/ai_controller_test.rb` (modify: append 1 test) | Integration contract test |

8 code files total (2 docs/spec/plan files stay untracked and are never added to commits).

---

### Task 1: Migration + schema

**Files:**
- Create: `db/migrate/20261221000001_add_needs_review_to_questions.rb`
- Modify: `db/schema.rb`

**Interfaces:**
- Produces: `Question#needs_review` (boolean, `null: false`, `default: false`).

- [ ] **Step 1: Write the migration**

```ruby
# db/migrate/20261221000001_add_needs_review_to_questions.rb
class AddNeedsReviewToQuestions < ActiveRecord::Migration[8.1]
  def change
    add_column :questions, :needs_review, :boolean, default: false, null: false
  end
end
```

- [ ] **Step 2: Run it and verify**

```bash
export RBENV_VERSION=3.3.6 DATABASE_HOST=127.0.0.1 DATABASE_PORT=13307 DATABASE_USER=root DATABASE_PASSWORD=password RAILS_ENV=development
bin/rails db:migrate
```
Expected: `== 20261221000001 AddNeedsReviewToQuestions: migrated`, and `db/schema.rb` shows `define(version: 2026_12_21_000001)` plus `t.boolean "needs_review", default: false, null: false` inside `create_table "questions"`. Confirm with `git diff -- db/schema.rb`: exactly the version bump and that one line.

- [ ] **Step 3: Commit**

```bash
git add db/migrate/20261221000001_add_needs_review_to_questions.rb db/schema.rb
git commit -m "feat: flag questions needing answer-key review (#164)"
```

---

### Task 2: AnswerKeyResolver

**Files:**
- Create: `app/services/answer_key_resolver.rb`
- Test: `test/services/answer_key_resolver_test.rb`

**Interfaces:**
- Produces: `AnswerKeyResolver.resolve(question_hash) -> { status: :found | :needs_review, correct_indices: [Integer, ...] }`. Input is one question hash from parsed JSON with string keys `"key_status"` and `"answers"`. Never mutates input.

- [ ] **Step 1: Write the failing test**

```ruby
# test/services/answer_key_resolver_test.rb
require "test_helper"

# Preguntas sintéticas: nada de contenido real de exámenes.
# Ver enarmapi#164.
class AnswerKeyResolverTest < ActiveSupport::TestCase
  def question(key_status, answers)
    { "key_status" => key_status, "answers" => answers }
  end

  def answers(*flags)
    flags.each_with_index.map { |flag, i| { "text" => "Opcion #{i}", "is_correct" => flag } }
  end

  test "found with one correct answer returns that index" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, true, false)))
    assert_equal :found, result[:status]
    assert_equal [ 1 ], result[:correct_indices]
  end

  test "found with several correct answers returns every index" do
    result = AnswerKeyResolver.resolve(question("found", answers(true, false, true)))
    assert_equal :found, result[:status]
    assert_equal [ 0, 2 ], result[:correct_indices]
  end

  test "missing, ambiguous, nil and unknown key_status never guess" do
    [ "missing", "ambiguous", nil, "unknown" ].each do |status|
      result = AnswerKeyResolver.resolve(question(status, answers(false, true, false)))
      assert_equal :needs_review, result[:status], "status=#{status.inspect}"
      assert_empty result[:correct_indices]
    end
  end

  test "found with zero marked answers is treated as needs_review" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, false)))
    assert_equal :needs_review, result[:status]
    assert_empty result[:correct_indices]
  end

  test "only literal true counts as a mark" do
    answers = [ { "text" => "A", "is_correct" => "true" }, { "text" => "B", "is_correct" => 1 } ]
    result = AnswerKeyResolver.resolve(question("found", answers))
    assert_equal :needs_review, result[:status]
  end

  test "malformed input does not raise and does not guess" do
    [ nil, {}, { "key_status" => "found" },
      { "key_status" => "found", "answers" => "no" },
      { "key_status" => "found", "answers" => [ nil, 7, "x" ] } ].each do |input|
      assert_equal :needs_review, AnswerKeyResolver.resolve(input)[:status]
    end
  end

  test "does not mutate the input" do
    input = question("found", answers(false, true))
    before = Marshal.load(Marshal.dump(input))
    AnswerKeyResolver.resolve(input)
    assert_equal before, input
  end
end
```

- [ ] **Step 2: Run test to verify it fails**

```bash
export RBENV_VERSION=3.3.6 DATABASE_HOST=127.0.0.1 DATABASE_PORT=13307 DATABASE_USER=root DATABASE_PASSWORD=password RAILS_ENV=test
bin/rails test test/services/answer_key_resolver_test.rb
```
Expected: ERROR `uninitialized constant AnswerKeyResolver`.

- [ ] **Step 3: Write minimal implementation**

```ruby
# app/services/answer_key_resolver.rb
# frozen_string_literal: true

# Decide si una pregunta importada de un PDF tiene una clave de respuestas
# confiable. Nunca adivina: sin clave explicita y valida pide revision humana.
# Ver enarmapi#164.
class AnswerKeyResolver
  def self.resolve(question)
    return needs_review unless question.is_a?(Hash) && question["key_status"] == "found"

    answers = question["answers"]
    return needs_review unless answers.is_a?(Array)

    indices = answers.each_index.select { |index| marked_correct?(answers[index]) }
    return needs_review if indices.empty?

    { status: :found, correct_indices: indices }
  end

  def self.marked_correct?(answer)
    answer.is_a?(Hash) && answer["is_correct"] == true
  end
  private_class_method :marked_correct?

  def self.needs_review
    { status: :needs_review, correct_indices: [] }
  end
  private_class_method :needs_review
end
```

- [ ] **Step 4: Run test to verify it passes**

Same command as Step 2. Expected: `8 runs, 0 failures, 0 errors`.

- [ ] **Step 5: Commit**

```bash
git add app/services/answer_key_resolver.rb test/services/answer_key_resolver_test.rb
git commit -m "feat: resolver de clave de respuestas a prueba de ambiguedad (#164)"
```

---

### Task 3: PDF prompt asks for the answer key

**Files:**
- Modify: `app/services/generative_ai_service.rb:57-92` (the `prompt` heredoc inside `parse_pdf_to_exam`)
- Test: `test/services/generative_ai_service_test.rb` (append one test)

**Interfaces:**
- Consumes: nothing new. `parse_pdf_to_exam(file)` keeps returning parsed JSON with `"exam_name"`, `"clinical_cases"`, `"standalone_questions"`; every question object now also carries `"key_status"`.

- [ ] **Step 1: Write the failing test** (append inside `GenerativeAiServiceTest`, before its final `end`)

```ruby
  test "the PDF prompt asks for the answer key and a key_status" do
    captured = nil
    fake_client = Object.new
    fake_client.define_singleton_method(:generate_content) do |args|
      captured = args
      Struct.new(:content).new('{"exam_name":"synthetic"}')
    end
    GenerativeAiService.stubs(:client).returns(fake_client)

    GenerativeAiService.parse_pdf_to_exam(StringIO.new("%PDF-1.4 synthetic"))

    prompt = captured[:contents][:parts][0][:text]
    assert_includes prompt, "key_status"
    assert_includes prompt, "clave de respuestas"
    assert_includes prompt, "[IMAGEN:"
    refute_includes prompt, "Todas las respuestas deben tener el campo 'is_correct' en false"
  end
```

- [ ] **Step 2: Run test to verify it fails**

```bash
bin/rails test test/services/generative_ai_service_test.rb -n "/PDF prompt/"
```
Expected: FAIL on `assert_includes prompt, "key_status"`.

- [ ] **Step 3: Replace the prompt heredoc**

Replace lines 57–92 of `app/services/generative_ai_service.rb` with:

```ruby
        prompt = <<~PROMPT
          Analiza el documento PDF adjunto y extrae la información para crear un examen médico.
          El examen puede contener casos clínicos (que tienen un nombre, una descripción y una o más preguntas) y preguntas sueltas (que no pertenecen a ningún caso clínico).
          Para cada pregunta, extrae las opciones de respuesta.
          IMPORTANTE:
          1. Lee la clave de respuestas del documento (tabla de respuestas, letras o marcas junto a la opción correcta). Solo las opciones que la clave confirma deben llevar 'is_correct' en true; las demás en false. Puede haber más de una opción correcta si la clave lo indica.
          2. Incluye en cada pregunta el campo 'key_status': 'found' si localizaste su clave y los campos is_correct la reflejan, 'missing' si el documento no trae clave para esa pregunta, o 'ambiguous' si la clave es poco clara o contradictoria. No infieras la respuesta del enunciado: ante la duda usa 'missing' o 'ambiguous'.
          3. Si encuentras una imagen o figura en el documento, descríbela dentro del texto del caso clínico o de la pregunta usando el formato [IMAGEN: descripción detallada de la imagen].
          4. Devuelve la información en formato JSON con la siguiente estructura:
          {
            "exam_name": "Nombre del examen",
            "clinical_cases": [
              {
                "name": "Nombre del caso clínico",
                "description": "Descripción del caso clínico...",
                "questions": [
                  {
                    "text": "Texto de la pregunta...",
                    "key_status": "found",
                    "answers": [
                      { "text": "Opción A", "is_correct": false },
                      { "text": "Opción B", "is_correct": true }
                    ]
                  }
                ]
              }
            ],
            "standalone_questions": [
              {
                "text": "Texto de la pregunta...",
                "key_status": "missing",
                "answers": [
                  { "text": "Opción A", "is_correct": false }
                ]
              }
            ]
          }
        PROMPT
```

- [ ] **Step 4: Run test to verify it passes**

```bash
bin/rails test test/services/generative_ai_service_test.rb
```
Expected: `3 runs, 0 failures, 0 errors` (the two existing exact-argument mock tests are unaffected: they cover `generate_question` and `generate_clinical_case`, not `parse_pdf_to_exam`).

- [ ] **Step 5: Commit**

```bash
git add app/services/generative_ai_service.rb test/services/generative_ai_service_test.rb
git commit -m "feat: el prompt del PDF pide la clave de respuestas y key_status (#164)"
```

---

### Task 4: Persist correct answers + needs_review + warnings

**Files:**
- Modify: `app/controllers/ai_controller.rb` (`bulk_create_exam` lines 20–94 and private section at line 101+)
- Test: `test/controllers/ai_controller_test.rb` (append one test)

**Interfaces:**
- Consumes: `AnswerKeyResolver.resolve` (Task 2) and the `key_status` per question (Task 3).
- Produces: response JSON gains `"warnings" => { "needs_review_questions" => Integer }`; questions gain `needs_review`.

- [ ] **Step 1: Write the failing test** (append inside `AiControllerTest`, before final `end`)

```ruby
  test "bulk create exam marks key answers correct and flags questions without a key" do
    category = categories(:one)
    fake_parsed_data = {
      "exam_name" => "Synthetic Exam",
      "clinical_cases" => [
        {
          "name" => "Synthetic Case", "description" => "Synthetic description",
          "questions" => [
            {
              "text" => "Q-found", "key_status" => "found",
              "answers" => [
                { "text" => "A", "is_correct" => false },
                { "text" => "B", "is_correct" => true },
                { "text" => "C", "is_correct" => false }
              ]
            },
            {
              "text" => "Q-ambiguous", "key_status" => "ambiguous",
              "answers" => [ { "text" => "A", "is_correct" => true } ]
            }
          ]
        }
      ],
      "standalone_questions" => [
        {
          "text" => "Q-missing", "key_status" => "missing",
          "answers" => [ { "text" => "A", "is_correct" => true } ]
        },
        {
          "text" => "Q-inconsistent", "key_status" => "found",
          "answers" => [ { "text" => "A", "is_correct" => false } ]
        }
      ]
    }
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(fake_parsed_data)
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    post "/ai/bulk_create_exam", params: { file: file, category_id: category.id }, headers: @auth_headers
    assert_response :created

    questions = Question.where(text: [ "Q-found", "Q-ambiguous", "Q-missing", "Q-inconsistent" ])
    assert_equal 4, questions.count

    found = questions.find_by!(text: "Q-found")
    assert_not found.needs_review
    assert_equal [ "B" ], found.answers.where(is_correct: true).pluck(:text)

    questions.where.not(id: found.id).each do |q|
      assert q.needs_review, "#{q.text} debe quedar pendiente de revision"
      assert_empty q.answers.where(is_correct: true), "#{q.text} no debe adivinar respuesta"
    end

    assert_equal 3, JSON.parse(@response.body).dig("warnings", "needs_review_questions")
  end
```

- [ ] **Step 2: Run test to verify it fails**

```bash
bin/rails test test/controllers/ai_controller_test.rb -n "/marks key answers/"
```
Expected: FAIL (`undefined method 'needs_review'` or all answers incorrect).

- [ ] **Step 3: Modify the controller**

Replace the whole `bulk_create_exam` method (lines 20–99) with:

```ruby
    def bulk_create_exam
        file = params[:file]
        category_id = params[:category_id]

        if file.nil? || category_id.nil?
            return render json: { error: "Archivo y categoría son requeridos" }, status: :bad_request
        end

        parsed_data = GenerativeAiService.parse_pdf_to_exam(file)
        @needs_review_count = 0

        ActiveRecord::Base.transaction do
            @exam = Exam.create!(
                name: parsed_data["exam_name"],
                category_id: category_id
            )

            if parsed_data["clinical_cases"]
                parsed_data["clinical_cases"].each do |cc_data|
                    clinical_case = ClinicalCase.create!(
                        name: cc_data["name"],
                        description: cc_data["description"],
                        category_id: category_id
                    )

                    cc_data["questions"].each do |q_data|
                        question = create_question_with_answers(
                            clinical_case.questions, { text: q_data["text"] }, q_data
                        )

                        @exam.exam_questions.create!(
                            question: question,
                            position: @exam.exam_questions.count + 1
                        )
                    end
                end
            end

            if parsed_data["standalone_questions"]
                parsed_data["standalone_questions"].each do |q_data|
                    question = create_question_with_answers(
                        Question, { text: q_data["text"], category_id: category_id }, q_data
                    )

                    @exam.exam_questions.create!(
                        question: question,
                        position: @exam.exam_questions.count + 1
                    )
                end
            end
        end

        render json: @exam.as_json(include: {
            exam_questions: {
                include: {
                    question: {
                        include: [ :answers, :clinical_case ]
                    }
                }
            }
        }).merge("warnings" => { "needs_review_questions" => @needs_review_count }), status: :created
    rescue GenerativeAiService::NotConfigured => e
        render json: { error: e.message, available: false }, status: :service_unavailable
    rescue => e
        render json: { error: e.message }, status: :unprocessable_entity
    end
```

Add to the private section (after `private`, before `ensure_ai_available`):

```ruby
    # Un solo punto de persistencia para los dos tipos de pregunta: el resolver
    # decide la clave y nunca se adivina. Ver enarmapi#164.
    def create_question_with_answers(scope, attributes, q_data)
        result = AnswerKeyResolver.resolve(q_data)
        question = scope.create!(**attributes, needs_review: result[:status] == :needs_review)

        Array(q_data["answers"]).each_with_index do |a_data, index|
            question.answers.create!(
                text: a_data["text"],
                is_correct: result[:correct_indices].include?(index)
            )
        end

        @needs_review_count += 1 if result[:status] == :needs_review
        question
    end
```

- [ ] **Step 4: Run test to verify it passes**

```bash
bin/rails test test/controllers/ai_controller_test.rb
```
Expected: all tests in the file pass, including the pre-existing `should bulk create exam from pdf` (its synthetic payload has no `key_status`, so those questions become `needs_review` — the existing assertions about counts, name and `:created` status remain valid).

- [ ] **Step 5: Commit**

```bash
git add app/controllers/ai_controller.rb test/controllers/ai_controller_test.rb
git commit -m "fix: importar la clave de respuestas del PDF y marcar pendientes de revision (#164)"
```

---

### Task 5: Full verification and reviewer handoff

**Files:** none (verification only).

- [ ] **Step 1: Full suite**

```bash
export RBENV_VERSION=3.3.6 DATABASE_HOST=127.0.0.1 DATABASE_PORT=13307 DATABASE_USER=root DATABASE_PASSWORD=password RAILS_ENV=test
bin/rails db:test:prepare
bin/rails test
```
Expected: `0 failures, 0 errors` (baseline on `origin/main` was ~614 runs; expect +~10).

- [ ] **Step 2: Rubocop + diff check**

```bash
RBENV_VERSION=3.3.6 bin/rubocop app/services/answer_key_resolver.rb app/services/generative_ai_service.rb app/controllers/ai_controller.rb db/migrate/20261221000001_add_needs_review_to_questions.rb test/services/answer_key_resolver_test.rb test/services/generative_ai_service_test.rb test/controllers/ai_controller_test.rb -f simple
git diff --check origin/main...HEAD
```
Expected: no offenses, clean diff. Note: the three existing app files use 4-space indentation; rubocop config may already tolerate it (it did on `origin/main`) — if it reports offenses, fix only lines introduced by this plan.

- [ ] **Step 3: Confirm scope**

```bash
git diff --name-only origin/main...HEAD | grep -vE '\.md$|^docs/' | wc -l
git rev-parse HEAD
```
Expected: `8` code files. Confirm the spec/plan docs under `docs/superpowers/` are NOT in the diff (never `git add -A` on this branch).

- [ ] **Step 4: Push and hand to reviewer BEFORE opening the PR**

```bash
git push -u origin <branch>
NOTIFY_PANE=wC:p3 PRTRACK_BIN=/usr/bin/true ~/.agents/bin/agent-notify wC:p4 DONE "..."
NOTIFY_PANE=wC:p3 PRTRACK_BIN=/usr/bin/true ~/.agents/bin/agent-notify wC:p2 DONE "..."
```
The notification must carry the real head, code-file count and full-suite result. Max 2 review rounds; fix findings on the same branch and re-push. Only after the reviewer signs off, open the PR with neutral text (no PDF/exam content, no personal data).

## Self-Review

- **Spec coverage:** prompt (Task 3), resolver (Task 2), persistence incl. shared helper and warnings (Task 4), schema (Task 1), synthetic tests (Tasks 2–4), no backfill (Global Constraints). All covered.
- **Placeholder scan:** none; every code step has full code.
- **Type consistency:** `AnswerKeyResolver.resolve` returns `:found`/`:needs_review` with `correct_indices` throughout; controller helper and tests use the same names. `needs_review` column is boolean in migration, schema and assertions.
