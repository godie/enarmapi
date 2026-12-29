class AiGenerateFlashcardsJob < ApplicationJob
  queue_as :ai

  MAX_FLASHCARD_TEXT_LENGTH = 2000

  class InvalidGeneratedFlashcards < StandardError; end

  def perform(ai_job_id, topic:, count:, difficulty:, save:, category_id: nil)
    ai_job = AiJob.find_by(id: ai_job_id)
    return unless ai_job

    return unless ai_job.claim_for_execution!
    ai_job.reload

    raw_suggestions = GenerativeAiService.generate_flashcards(topic, count, difficulty)
    suggestions = validate_and_bound_suggestions(raw_suggestions, count)

    result = if save
      save_flashcards(ai_job.user, suggestions, category_id: category_id).as_json
    else
      suggestions
    end

    ai_job.mark_completed!(result)
  rescue Flashcard::PendingCapExceeded
    ai_job&.mark_failed!(Flashcard.pending_cap_error_message, error_status: 422)
  rescue InvalidGeneratedFlashcards => e
    Rails.logger.warn("AiGenerateFlashcardsJob(#{ai_job_id}): invalid AI output - #{e.message}")
    ai_job&.mark_failed!("No se pudieron generar las flashcards", error_status: 422)
  rescue GenerativeAiService::NotConfigured => e
    Rails.logger.info("AiGenerateFlashcardsJob(#{ai_job_id}): servicio de IA no configurado")
    ai_job&.mark_failed!(e.message, error_status: 503)
  rescue StandardError => e
    # Never leak provider URLs, API keys, or prompt text in logs or job errors.
    Rails.logger.error("AiGenerateFlashcardsJob(#{ai_job_id}) failed (#{e.class})")
    ai_job&.mark_failed!("No se pudieron generar las flashcards", error_status: 422)
  end

  private

  def validate_and_bound_suggestions(raw_suggestions, max_count)
    raise InvalidGeneratedFlashcards, "expected non-empty array" unless raw_suggestions.is_a?(Array) && raw_suggestions.any?

    raw_suggestions.first(max_count).map do |item|
      raise InvalidGeneratedFlashcards, "expected hash item" unless item.is_a?(Hash)

      front = item["front"]
      back = item["back"]
      unless front.is_a?(String) && back.is_a?(String)
        raise InvalidGeneratedFlashcards, "expected string front and back"
      end

      front = front.strip
      back = back.strip
      if front.blank? || back.blank?
        raise InvalidGeneratedFlashcards, "blank front or back"
      end

      if front.length > MAX_FLASHCARD_TEXT_LENGTH || back.length > MAX_FLASHCARD_TEXT_LENGTH
        raise InvalidGeneratedFlashcards, "flashcard text exceeds #{MAX_FLASHCARD_TEXT_LENGTH} characters"
      end

      { "front" => front, "back" => back }
    end
  end

  def save_flashcards(user, suggestions, category_id: nil)
    attributes_list = suggestions.map do |s|
      {
        front: s["front"],
        back: s["back"],
        category_id: category_id,
        status: "waiting_approval"
      }
    end

    Flashcard.create_for_user!(
      user: user,
      attributes_list: attributes_list,
      enforce_pending_cap: true
    )
  end
end
