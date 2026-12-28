require "gemini-ai"
require "base64"
require_relative "ai_provider"

# Fachada unica de generacion con IA: el proveedor activo se resuelve desde
# AiSettings (BD) o ENV en AiProvider (google, openai_compatible, anthropic_compatible).
# Nunca fija is_correct: las sugerencias van a los campos de revision (#232).
class GenerativeAiService
    # El servicio de IA no esta disponible hasta que se configure el proveedor.
    # Se usa un mensaje generico para no filtrar el error real al cliente.
    class NotConfigured < StandardError; end
    # El error del proveedor/parser puede contener fragmentos del documento:
    # solo se propaga una etiqueta fija, nunca e.message. Ver enarmapi#164.
    class ParseFailed < StandardError; end
    # Archivo invalido, vacio o que excede el limite permitido antes de leerlo.
    class InvalidFile < StandardError; end

    MAX_PDF_SIZE = 15.megabytes
    ALLOWED_PDF_TYPE = "application/pdf"
    MESSAGE = AiProvider::NOT_CONFIGURED_MESSAGE
    PARSE_ERROR_MESSAGE = "No se pudo procesar el documento"
    GENERATION_ERROR_MESSAGE = "No se pudo generar la respuesta con IA"

    def self.configured?
        AiProvider.configured?
    end

    DEFAULT_OPEN_TIMEOUT = AiProvider::OPEN_TIMEOUT
    DEFAULT_READ_TIMEOUT = AiProvider::READ_TIMEOUT

    # Cliente Gemini legacy (se conserva por compatibilidad de tests y para el
    # proveedor google; los demas proveedores usan AiProvider directamente).
    def self.client(model: "gemini-1.5-flash", api_key: ENV["GOOGLE_API_KEY"],
                    open_timeout: DEFAULT_OPEN_TIMEOUT, read_timeout: DEFAULT_READ_TIMEOUT)
        raise NotConfigured, MESSAGE unless api_key.present?

        Gemini.new(
            credentials: {
                service: "generative-language-api",
                api_key: api_key
            },
            options: {
                model: model,
                server_sent_events: true,
                connection: {
                    request: {
                        open_timeout: open_timeout,
                        read_timeout: read_timeout,
                        timeout: read_timeout
                    }
                }
            }
        )
    end

    def self.generate_question(prompt)
        normalize_generated_answers(
            generate_json("Generate a multiple choice question with 4 answers based on the following prompt: #{prompt}. The response should be a JSON object with the following structure: {\"question\": \"...\", \"answers\": [{\"text\": \"...\", \"is_correct\": false}, ...]}")
        )
    end

    def self.generate_clinical_case(prompt)
        normalize_generated_answers(
            generate_json("Generate a clinical case with a name, a description, and 3 multiple choice questions with 4 answers each based on the following prompt: #{prompt}. The response should be a JSON object with the following structure: {\"name\": \"...\", \"description\": \"...\", \"questions\": [{\"text\": \"...\", \"answers\": [{\"text\": \"...\", \"is_correct\": false}, ...]}, ...]}")
        )
    end

    def self.generate_flashcards(topic, count, difficulty)
        prompt = "Genera #{count} flashcards de medicina sobre el tema '#{topic}' con dificultad #{difficulty}. " \
                 "Cada flashcard debe tener un 'front' (pregunta o concepto) y un 'back' (respuesta corta o explicación). " \
                 "Devuelve un array JSON de objetos con las llaves 'front' y 'back'."

        generate_json(prompt)
    end

    def self.parse_pdf_to_exam(file)
        raw_bytes = read_pdf_bytes(file)
        prompt = pdf_prompt
        generate_json(prompt, pdf_bytes: raw_bytes, failure_message: PARSE_ERROR_MESSAGE)
    rescue NotConfigured, InvalidFile
        raise # 503 generico o archivo invalido, no un error de parseo
    end

    # Unico punto de llamada y parseo estricto de JSON para todos los proveedores.
    def self.generate_json(prompt, pdf_bytes: nil, failure_message: GENERATION_ERROR_MESSAGE)
        provider = AiProvider.from_active
        text = provider.generate_text(prompt, pdf_bytes: pdf_bytes)
        AiProvider.parse_json(text)
    rescue AiProvider::NotConfigured
        raise NotConfigured, MESSAGE
    rescue StandardError => e
        # Solo la clase del error: nunca e.message (puede traer prompt/PII).
        label = failure_message == PARSE_ERROR_MESSAGE ? "PDF parse failed" : "AI generation failed"
        Rails.logger.error "#{label} (#{e.class})"
        raise ParseFailed, failure_message
    end

    # Invariante #232: ninguna generacion de IA puede marcar is_correct en true.
    def self.normalize_generated_answers(parsed)
        return parsed unless parsed.is_a?(Hash)

        Array(parsed["answers"]).each { |a| a["is_correct"] = false if a.is_a?(Hash) }
        Array(parsed["questions"]).each do |question|
            next unless question.is_a?(Hash)

            Array(question["answers"]).each { |a| a["is_correct"] = false if a.is_a?(Hash) }
        end
        parsed
    end
    private_class_method :normalize_generated_answers

    def self.pdf_prompt
        <<~PROMPT
          Analiza el documento PDF adjunto y extrae la información para crear un examen médico.
          El examen puede contener casos clínicos (que tienen un nombre, una descripción y una o más preguntas) y preguntas sueltas (que no pertenecen a ningún caso clínico).
          Para cada pregunta, extrae las opciones de respuesta.
          IMPORTANTE:
          1. Extrae SOLO la estructura: nombre del examen, casos clínicos, preguntas, sus opciones y 'key_ref' (el número con el que cada pregunta aparece en el documento). La clave de respuestas la confirma después una persona: NO marques ninguna opción como correcta, todas deben llevar 'is_correct' en false.
          2. Como AYUDA para la revisión humana (solo una sugerencia, nunca una clave confirmada), incluye en cada pregunta 'suggested_letters' (letras de las opciones que parecen correctas según el documento, p. ej. ["B"]; cadena vacía [] si no hay indicios) y 'suggestion_justification' (justificación breve en una frase). Puede haber más de una letra sugerida. No cambies 'is_correct' por esto.
          3. Si el documento trae una sección de clave de respuestas, transcríbela LITERALMENTE en 'answer_key_text' (una entrada por línea, p. ej. '1. B') para facilitar la revisión humana; si no existe, devuelve una cadena vacía. No la interpretes ni la inventes.
          4. Si encuentras una imagen o figura en el documento, descríbela dentro del texto del caso clínico o de la pregunta usando el formato [IMAGEN: descripción detallada de la imagen].
          5. Devuelve la información en formato JSON con la siguiente estructura:
          {
            "exam_name": "Nombre del examen",
            "answer_key_text": "1. B\\n2. A",
            "clinical_cases": [
              {
                "name": "Nombre del caso clínico",
                "description": "Descripción del caso clínico...",
                "questions": [
                  {
                    "text": "Texto de la pregunta...",
                    "key_ref": "1",
                    "suggested_letters": ["B"],
                    "suggestion_justification": "Justificación breve de la sugerencia",
                    "answers": [
                      { "text": "Opción A", "is_correct": false },
                      { "text": "Opción B", "is_correct": false }
                    ]
                  }
                ]
              }
            ],
            "standalone_questions": [
              {
                "text": "Texto de la pregunta...",
                "key_ref": "2",
                "suggested_letters": [],
                "suggestion_justification": "",
                "answers": [
                  { "text": "Opción A", "is_correct": false },
                  { "text": "Opción B", "is_correct": false }
                ]
              }
            ]
          }
        PROMPT
    end
    private_class_method :pdf_prompt

    def self.read_pdf_bytes(file)
        raise InvalidFile, "El archivo debe ser un PDF válido" unless file.respond_to?(:read)

        if file.respond_to?(:size)
            size = file.size
            raise InvalidFile, "El archivo PDF está vacío" if size && size <= 0
            raise InvalidFile, "El archivo PDF no debe superar 15 MB" if size && size > MAX_PDF_SIZE
        end

        file.rewind if file.respond_to?(:rewind)
        raw_bytes = file.read(MAX_PDF_SIZE + 1)
        raise InvalidFile, "El archivo PDF está vacío" if raw_bytes.nil? || raw_bytes.empty?
        raise InvalidFile, "El archivo PDF no debe superar 15 MB" if raw_bytes.bytesize > MAX_PDF_SIZE

        raw_bytes
    end
    private_class_method :read_pdf_bytes
end
