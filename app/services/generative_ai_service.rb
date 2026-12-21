require "gemini-ai"
require "base64"

class GenerativeAiService
    # El servicio de IA no esta disponible hasta que se configure la API key.
    # Se usa un mensaje generico para no filtrar el error real al cliente.
    class NotConfigured < StandardError; end
    # El error del proveedor/parser puede contener fragmentos del documento:
    # solo se propaga una etiqueta fija, nunca e.message. Ver enarmapi#164.
    class ParseFailed < StandardError; end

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
        file_content = Base64.strict_encode64(file.read)

        prompt = <<~PROMPT
          Analiza el documento PDF adjunto y extrae la información para crear un examen médico.
          El examen puede contener casos clínicos (que tienen un nombre, una descripción y una o más preguntas) y preguntas sueltas (que no pertenecen a ningún caso clínico).
          Para cada pregunta, extrae las opciones de respuesta.
          IMPORTANTE:
          1. Transcribe LITERALMENTE la sección de clave de respuestas del documento en 'answer_key_text' (una entrada por línea, con el número de pregunta y la letra o letras, p. ej. '1. B'). Si no existe tal sección, devuelve una cadena vacía. No la interpretes ni la reescribas.
          2. Lee esa clave y marca 'is_correct' en true solo en las opciones que la clave confirma; las demás en false. Puede haber más de una opción correcta si la clave lo indica. Incluye en cada pregunta 'key_ref': el número con el que la pregunta aparece en el documento, para cotejarlo con la clave.
          3. Incluye en cada pregunta el campo 'key_status': 'found' si localizaste su clave y los campos is_correct la reflejan, 'missing' si el documento no trae clave para esa pregunta, o 'ambiguous' si la clave es poco clara o contradictoria. No infieras la respuesta del enunciado ni inventes claves: ante la duda usa 'missing' o 'ambiguous'.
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
                "key_ref": "2",
                "key_status": "missing",
                "answers": [
                  { "text": "Opción A", "is_correct": false }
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
    rescue StandardError => e
        Rails.logger.error "PDF parse failed (#{e.class})"
        raise ParseFailed, PARSE_ERROR_MESSAGE
    end
end
