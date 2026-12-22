require "gemini-ai"
require "base64"

class GenerativeAiService
    # El servicio de IA no esta disponible hasta que se configure la API key.
    # Se usa un mensaje generico para no filtrar el error real al cliente.
    class NotConfigured < StandardError; end
    # El error del proveedor/parser puede contener fragmentos del documento:
    # solo se propaga una etiqueta fija, nunca e.message. Ver enarmapi#164.
    class ParseFailed < StandardError; end
    # Archivo invalido, vacio o que excede el limite permitido antes de leerlo.
    class InvalidFile < StandardError; end

    MAX_PDF_SIZE = 15.megabytes
    ALLOWED_PDF_TYPE = "application/pdf"
    MESSAGE = "La generacion con IA todavia no esta disponible"
    PARSE_ERROR_MESSAGE = "No se pudo procesar el documento"

    def self.configured?
        ENV["GOOGLE_API_KEY"].present?
    end

    def self.client(model: "gemini-1.5-flash")
        raise NotConfigured, MESSAGE unless configured?

        Gemini.new(
            credentials: {
                service: "generative-language-api",
                api_key: ENV["GOOGLE_API_KEY"]
            },
            options: { model: model, server_sent_events: true }
        )
    end

    def self.generate_question(prompt)
        response = client.generate_content(
            { contents: { role: "user", parts: { text: "Generate a multiple choice question with 4 answers based on the following prompt: #{prompt}. The response should be a JSON object with the following structure: {\"question\": \"...\", \"answers\": [{\"text\": \"...\", \"is_correct\": boolean}, ...]}" } } }
        )
        JSON.parse(response.content)
    end

    def self.generate_clinical_case(prompt)
        response = client.generate_content(
            { contents: { role: "user", parts: { text: "Generate a clinical case with a name, a description, and 3 multiple choice questions with 4 answers each based on the following prompt: #{prompt}. The response should be a JSON object with the following structure: {\"name\": \"...\", \"description\": \"...\", \"questions\": [{\"text\": \"...\", \"answers\": [{\"text\": \"...\", \"is_correct\": boolean}, ...]}, ...]}" } } }
        )
        JSON.parse(response.content)
    end

    def self.generate_flashcards(topic, count, difficulty)
        prompt = "Genera #{count} flashcards de medicina sobre el tema '#{topic}' con dificultad #{difficulty}. " \
                 "Cada flashcard debe tener un 'front' (pregunta o concepto) y un 'back' (respuesta corta o explicación). " \
                 "Devuelve un array JSON de objetos con las llaves 'front' y 'back'."

        response = client.generate_content(
            { contents: { role: "user", parts: { text: prompt } } }
        )

        json_content = response.content.gsub(/```json\n?/, "").gsub(/```\n?/, "").strip
        JSON.parse(json_content)
    end

    def self.parse_pdf_to_exam(file)
        file_content = Base64.strict_encode64(read_pdf_bytes(file))

        prompt = <<~PROMPT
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

        response = client.generate_content(
          {
            contents: {
              role: "user",
              parts: [
                { text: prompt },
                {
                  inline_data: {
                    mime_type: "application/pdf",
                    data: file_content
                  }
                }
              ]
            }
          }
        )

        # Remove markdown code blocks if present
        json_content = response.content.gsub(/```json\n?/, "").gsub(/```\n?/, "").strip
        JSON.parse(json_content)
    rescue NotConfigured, InvalidFile
        raise # 503 generico o archivo invalido, no un error de parseo
    rescue StandardError => e
        Rails.logger.error "PDF parse failed (#{e.class})"
        raise ParseFailed, PARSE_ERROR_MESSAGE
    end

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
