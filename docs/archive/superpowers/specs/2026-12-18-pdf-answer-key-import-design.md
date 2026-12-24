# Design: PDF importer reads the answer key (#164)

## Problem

`GenerativeAiService.parse_pdf_to_exam` asks Gemini to set every `is_correct` to `false`, and `AiController#bulk_create_exam` hardcodes `is_correct: false` when persisting. Result: imported questions have no correct answer, so every player answer is scored wrong. The maintainer confirmed the source PDFs **do** include an answer key.

## Goals

- Read the key from the PDF and mark exactly the key-confirmed answer(s) correct per question.
- Fail safe: never guess. If the key is missing or ambiguous, import the question with all answers incorrect and flag it for review.
- Do not change how existing question/answer scoring works: `UserAnswer` already copies `answer.is_correct?` at answer time.
- Synthetic fixtures only in tests. No real PDF content, exam content, or personal data in the repo, issues, or PRs.

## Non-goals

- Backfilling the ~already-imported production questions (issue #164 checkbox 3, and #218). Out of scope; this change affects future imports only.
- Changing the AI client configuration or model.

## Design

### 1. Prompt (`app/services/generative_ai_service.rb`)

Replace instruction 1 (currently "all answers false") with:

- Read the document's answer key (e.g. a key/answer table or letters next to the correct options).
- Set `is_correct: true` **only** on options the key confirms; multiple correct options are allowed.
- Add a per-question field `key_status` with exactly one of these values:
  - `found` — the key for this question was located and the `is_correct` flags reflect it.
  - `missing` — no key for this question exists in the document.
  - `ambiguous` — the key is present but unclear/contradictory.
- Do not infer an answer from question wording; if unsure, use `missing` or `ambiguous`.

Update the JSON example in the prompt to show `key_status` on each question and at least one `is_correct: true`. Keep the existing `[IMAGEN: ...]` rule unchanged.

### 2. Resolver (`app/services/answer_key_resolver.rb`, new)

Plain Ruby, no Rails dependencies. One public method:

```
AnswerKeyResolver.resolve(question_hash) -> { status: :found | :needs_review, correct_indices: [<index>, ...] }

`question_hash` is one question object from the parsed JSON (contains `key_status` and `answers`).
```

Rules (fail-safe, evaluated in this order):

1. `key_status == "found"` **and** at least one answer has `is_correct == true` → `status: :found`, `correct_indices` = those answer indices (may be more than one).
2. Anything else — `key_status` absent/nil/unknown, `missing`, `ambiguous`, or `found` with zero `true` flags — → `status: :needs_review`, `correct_indices: []`.

Non-boolean `is_correct` values (e.g. strings) are not trusted: only literal `true` counts. Missing/non-array `answers` yields `needs_review`. The resolver must not mutate its input.

### 3. Persistence (`app/controllers/ai_controller.rb`)

In `bulk_create_exam`:

- Add a private helper `create_question_with_answers(attributes, answers_data)` that:
  1. calls `AnswerKeyResolver.resolve(answers_data: ...)`,
  2. creates the question with `needs_review: true` when unresolved (false otherwise),
  3. creates each answer with `is_correct: answers.index ∈ correct_indices`,
  4. returns the question.
- Use the helper in both existing loops (clinical-case questions and standalone questions) so behavior cannot drift.
- Accumulate a `warnings` summary in the JSON response: `{ needs_review_questions: <count> }` plus, optionally, the question indexes that were flagged. Never include question/answer text in the response or logs.

The existing all-or-nothing `ActiveRecord::Base.transaction` stays.

### 4. Schema

New migration adds a nullable boolean `needs_review` to `questions`, `default: false, null: false`. Regenerate `db/schema.rb`. No index needed unless a query need appears (YAGNI).

### 5. Tests (synthetic data only)

- `test/services/answer_key_resolver_test.rb`: found single, found multiple, `missing`, `ambiguous`, nil/unknown `key_status`, `found` with zero marked, non-boolean `is_correct`, missing answers, input not mutated.
- `test/controllers/ai_controller_test.rb`: extend with made-up parsed JSON asserting correct flags are persisted, `needs_review` set only when unresolved, and warning counts. Existing tests keep passing.

## Risks

- Model may return `key_status: found` with flags on a question whose key is actually ambiguous. Mitigated by requiring ≥1 explicit `true` and by the "never guess" rule; human review still possible via `needs_review`.
- Small code duplication risk if a future third import path appears; the shared helper and resolver keep the current two paths aligned.
