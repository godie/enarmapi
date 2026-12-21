# frozen_string_literal: true

# Decide si una pregunta importada de un PDF tiene una clave de respuestas
# verificable. Nunca adivina: la clave debe venir de la transcripcion LITERAL
# de la tabla de respuestas del documento (answer_key_text), que se parsea aqui
# con Ruby y se coteja con el identificador de pregunta (key_ref) y con las
# marcas is_correct del modelo. Si algo no cuadra, needs_review y ninguna
# respuesta correcta hasta aprobacion humana. Ver enarmapi#164.
class AnswerKeyResolver
  LETTER_INDEX = { "A" => 0, "B" => 1, "C" => 2, "D" => 3 }.freeze

  def self.resolve(question, key_text = nil)
    return needs_review unless valid_question?(question)

    indices = key_indices(key_text, question["key_ref"])
    return needs_review if indices.nil? || indices.empty?
    return needs_review unless indices.all? { |i| i < question["answers"].size }
    return needs_review unless question["key_status"] == "found"

    marked = question["answers"].each_index.select { |i| question["answers"][i]["is_correct"] }
    return needs_review unless marked.sort == indices

    { status: :found, correct_indices: indices }
  end

  # Payload completo y estricto: todas las opciones con texto y flag booleano.
  def self.valid_question?(question)
    return false unless question.is_a?(Hash)

    answers = question["answers"]
    return false unless answers.is_a?(Array) && answers.any? && answers.size <= 4
    return false unless question["key_ref"].to_s.strip.match?(/\A\d+\z/)

    answers.all? do |answer|
      answer.is_a?(Hash) && answer["text"].is_a?(String) && answer["text"].strip.present? &&
        [ true, false ].include?(answer["is_correct"])
    end
  end
  private_class_method :valid_question?

  # Tabla "1. B" / "2. A, C", una entrada por linea. Devuelve nil si la clave
  # del identificador no existe, es ilegible o aparece contradictoria.
  def self.key_indices(key_text, ref)
    return nil unless key_text.is_a?(String)

    ref = ref.to_s.strip
    return nil if ref.empty?

    found = nil
    key_text.each_line do |line|
      line = line.strip
      next if line.empty?

      match = /\A(\d+)\s*[.):-]?\s*(.*)\z/.match(line)
      next unless match && match[1] == ref

      letters = match[2].upcase
      return nil unless letters.match?(/\A[A-D](?:\s*[,;]\s*[A-D])*\z/)

      indices = letters.scan(/[A-D]/).uniq.map { |letter| LETTER_INDEX[letter] }.sort
      return nil if found && found != indices # clave contradictoria

      found = indices
    end
    found
  end
  private_class_method :key_indices

  def self.needs_review
    { status: :needs_review, correct_indices: [] }
  end
  private_class_method :needs_review
end
