require "json"
require "net/http"

class GeminiAdapter
  INVALID_BRIEF_MESSAGE = "Gemini returned an invalid Brief. Please try again."
  UNREADABLE_RESPONSE_MESSAGE = "Gemini returned an unreadable Brief response."
  NOT_CONFIGURED_MESSAGE = "Gemini is not configured. Set GEMINI_API_KEY before submitting a new Brief."

  class Error < StandardError; end
  class TerminalError < Error; end
  class SubmissionTimeout < Error; end
  class RetryableError < Error
    attr_reader :retry_after_seconds

    def initialize(message, retry_after_seconds: nil)
      super(message)
      @retry_after_seconds = retry_after_seconds
    end
  end

  class SubmissionResponseError < RetryableError
    attr_reader :interaction_id

    def initialize(message, interaction_id: nil)
      super(message)
      @interaction_id = interaction_id
    end
  end

  Interaction = Struct.new(:id, :status, :brief, :message, keyword_init: true)

  INTERACTIONS_URI = URI("https://generativelanguage.googleapis.com/v1beta/interactions")

  def self.configured?
    ENV["GEMINI_API_KEY"].present?
  end

  def create_interaction(source_url:, output_language:)
    response = request(Net::HTTP::Post, INTERACTIONS_URI, body: interaction_payload(source_url:, output_language:))
    raise SubmissionTimeout, "Gemini submission timed out. Please retry manually." if response.code.to_i == 408
    interaction_from_response(response, require_id: true, source_url:, output_language:)
  rescue Net::ReadTimeout, Net::WriteTimeout => error
    raise SubmissionTimeout, "Gemini submission timed out. Please retry manually: #{error.message}"
  rescue RetryableError => error
    raise SubmissionResponseError.new(error.message, interaction_id: interaction_id_from_response(response)) if response.is_a?(Net::HTTPSuccess)

    raise
  rescue JSON::ParserError, KeyError, ArgumentError => error
    message = "Gemini returned an unreadable interaction: #{error.message}"
    raise SubmissionResponseError.new(message, interaction_id: interaction_id_from_response(response)) if response.is_a?(Net::HTTPSuccess)

    raise RetryableError, message
  rescue Net::OpenTimeout, SocketError => error
    raise RetryableError, "Gemini is temporarily unavailable: #{error.message}"
  end

  def get_interaction(id, source_url:, output_language:)
    uri = URI("#{INTERACTIONS_URI}/#{URI.encode_www_form_component(id)}")
    response = request(Net::HTTP::Get, uri)
    interaction = interaction_from_response(response, require_id: true, source_url:, output_language:)
    raise RetryableError, "Gemini returned a different interaction ID." unless interaction.id == id

    interaction
  rescue JSON::ParserError, KeyError, ArgumentError => error
    raise RetryableError, "Gemini returned an unreadable interaction: #{error.message}"
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError => error
    raise RetryableError, "Gemini is temporarily unavailable: #{error.message}"
  end

  def cancel_interaction(id)
    uri = URI("#{INTERACTIONS_URI}/#{URI.encode_www_form_component(id)}/cancel")
    response = request(Net::HTTP::Post, uri)
    return if response.is_a?(Net::HTTPSuccess)

    raise provider_error(response, response_body_from(response))
  rescue JSON::ParserError, KeyError, ArgumentError => error
    raise RetryableError, "Gemini returned an unreadable cancellation response: #{error.message}"
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError => error
    raise RetryableError, "Gemini is temporarily unavailable: #{error.message}"
  end

  private

  def interaction_from_response(response, require_id: false, source_url:, output_language:)
    response_body = response_body_from(response)
    raise provider_error(response, response_body) unless response.is_a?(Net::HTTPSuccess)

    id = response_body["id"]
    status = response_body["status"]
    if require_id && (!id.is_a?(String) || id.blank?)
      raise RetryableError, "Gemini did not return a valid interaction ID."
    end
    raise RetryableError, UNREADABLE_RESPONSE_MESSAGE if status.blank?

    brief = if status == "completed"
      output_text = output_text_from(response_body)
      raise RetryableError, UNREADABLE_RESPONSE_MESSAGE unless output_text.is_a?(String)

      generated_brief_from(JSON.parse(output_text), source_url:, output_language:)
    end

    details = response_body["error"]
    message = details["message"] if details.is_a?(Hash)
    errors = response_body["errors"]
    message ||= errors.filter_map { |error| error["message"].presence if error.is_a?(Hash) }.first if errors.is_a?(Array)
    message ||= response_body["message"]
    Interaction.new(id:, status:, brief:, message: message.presence)
  end

  def interaction_id_from_response(response)
    body = JSON.parse(response.body)
    id = body["id"] if body.is_a?(Hash)
    id if id.is_a?(String) && id.present?
  rescue JSON::ParserError, TypeError
    nil
  end

  def response_body_from(response)
    response_body = JSON.parse(response.body)
    raise RetryableError, UNREADABLE_RESPONSE_MESSAGE unless response_body.is_a?(Hash)

    response_body
  end

  def output_text_from(response_body)
    return response_body["output_text"] if response_body["output_text"].is_a?(String)

    steps = response_body["steps"]
    return unless steps.is_a?(Array)

    model_output = steps.reverse.find { |step| step.is_a?(Hash) && step["type"] == "model_output" }
    content = model_output&.fetch("content", nil)
    return unless content.is_a?(Array)

    content.filter_map { |part| part["text"] if part.is_a?(Hash) && part["type"] == "text" }.join.presence
  end

  def interaction_payload(source_url:, output_language:)
    model = ENV.fetch("GEMINI_MODEL", "gemini-3.6-flash")
    {
      model:,
      background: true,
      input: [
        { type: "text", text: prompt(output_language) },
        { type: "video", uri: source_url }
      ],
      response_format: [ { type: "text", mime_type: "application/json", schema: response_schema } ]
    }
  end

  def request(http_method, uri, body: nil)
    request = http_method.new(uri)
    request["x-goog-api-key"] = ENV.fetch("GEMINI_API_KEY")
    request["Content-Type"] = "application/json"
    request.body = JSON.generate(body) if body

    Rails.logger.info("gemini.request method=#{http_method.name.demodulize} path=#{uri.path}")
    Net::HTTP.start(INTERACTIONS_URI.host, INTERACTIONS_URI.port, use_ssl: true, open_timeout: 10, read_timeout: 120) do |http|
      response = http.request(request)
      Rails.logger.info("gemini.response status=#{response.code}")
      response
    end
  end

  def provider_error(response, response_body)
    error_details = response_body["error"]
    message = error_details["message"] if error_details.is_a?(Hash)
    message ||= "Gemini did not complete the analysis."
    if [ 408, 429 ].include?(response.code.to_i) || response.code.to_i >= 500
      return RetryableError.new(message, retry_after_seconds: retry_after_seconds(response, error_details))
    end

    TerminalError.new(message)
  end

  def retry_after_seconds(response, error_details)
    header = response["retry-after"] if response.is_a?(Net::HTTPResponse)
    header_delay = header.to_s.match?(/\A\d+(?:\.\d+)?\z/) ? header.to_f : nil
    if header.present? && !header_delay
      begin
        header_delay = Time.httpdate(header) - Time.current
      rescue ArgumentError
        header_delay = nil
      end
    end
    return header_delay if header_delay&.positive? && header_delay.finite?

    details = error_details["details"] if error_details.is_a?(Hash)
    retry_delay = details&.filter_map { |detail| detail["retryDelay"] if detail.is_a?(Hash) }&.first
    structured_delay = retry_delay.to_s[/\A(\d+(?:\.\d+)?)s\z/, 1]&.to_f
    return structured_delay if structured_delay&.positive?

    message = error_details["message"] if error_details.is_a?(Hash)
    message.to_s[/retry in\s+(\d+(?:\.\d+)?)s/i, 1]&.to_f
  end

  def prompt(output_language)
    <<~PROMPT
      Create a detailed, source-faithful Brief in #{output_language}. Use only the supplied public YouTube video.
      Preserve concrete claims, figures, names, caveats, attribution, uncertainty, and reasoning. Do not add fact checking, outside context, or advice.
      Return five to ten concise key conclusions and thematic sections with detailed prose.
    PROMPT
  end

  def response_schema
    {
      type: "object",
      properties: {
        source_title: { type: "string" },
        source_channel: { type: "string" },
        published_on: { type: "string", description: "ISO 8601 publication date" },
        duration_seconds: { type: "integer" },
        content_markdown: { type: "string", description: "The complete Brief in Markdown" },
        structured_content: {
          type: "object",
          properties: {
            sections: {
              type: "array",
              items: {
                type: "object",
                properties: { heading: { type: "string" }, body: { type: "string" } },
                required: %w[heading body]
              }
            }
          },
          required: [ "sections" ]
        },
        key_conclusions: { type: "array", minItems: 5, maxItems: 10, items: { type: "string" } }
      },
      required: %w[source_title source_channel published_on duration_seconds content_markdown structured_content key_conclusions]
    }
  end

  def generated_brief_from(response, source_url:, output_language:)
    validate_generated_brief!(response)

    GeneratedBrief.new(
      source_url: source_url,
      source_title: response.fetch("source_title"),
      source_channel: response.fetch("source_channel"),
      published_on: Date.iso8601(response.fetch("published_on")),
      duration_seconds: response.fetch("duration_seconds"),
      output_language: output_language,
      content_markdown: response.fetch("content_markdown"),
      structured_content: response.fetch("structured_content"),
      key_conclusions: response.fetch("key_conclusions")
    )
  end

  def validate_generated_brief!(response)
    raise RetryableError, INVALID_BRIEF_MESSAGE unless response.is_a?(Hash)

    required_text = %w[source_title source_channel content_markdown]
    structured_content = response["structured_content"]
    sections = structured_content["sections"] if structured_content.is_a?(Hash)
    conclusions = response["key_conclusions"]

    return if required_text.all? { |field| response[field].present? } &&
      response["published_on"].present? &&
      response["duration_seconds"].is_a?(Integer) && response["duration_seconds"].positive? &&
      valid_sections?(sections) && valid_conclusions?(conclusions)

    raise RetryableError, INVALID_BRIEF_MESSAGE
  end

  def valid_sections?(sections)
    sections.is_a?(Array) && sections.any? && sections.all? do |section|
      section.is_a?(Hash) && section.fetch("heading").present? && section.fetch("body").present?
    end
  rescue KeyError
    false
  end

  def valid_conclusions?(conclusions)
    conclusions.is_a?(Array) && conclusions.length.between?(5, 10) && conclusions.all?(&:present?)
  end
end
