require "test_helper"

class GeminiAdapterTest < ActiveSupport::TestCase
  SOURCE_URL = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
  ENDPOINT = "https://generativelanguage.googleapis.com/v1beta/interactions"

  test "starts a background interaction and returns its id and status" do
    stub_gemini(body: { id: "interaction-123", status: "in_progress" }.to_json)

    interaction = GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")

    assert_equal "interaction-123", interaction.id
    assert_equal "in_progress", interaction.status
    assert_requested :post, ENDPOINT do |request|
      JSON.parse(request.body)["background"] == true
    end
  end

  test "retrieves a completed background interaction and parses its Brief" do
    stub_request(:get, "#{ENDPOINT}/interaction-123").to_return(
      status: 200,
      body: { id: "interaction-123", status: "completed", output_text: valid_brief.to_json }.to_json,
      headers: { "Content-Type" => "application/json" }
    )

    interaction = GeminiAdapter.new.get_interaction("interaction-123", source_url: SOURCE_URL, output_language: "en")

    assert_equal "completed", interaction.status
    assert_equal "Source title", interaction.brief.source_title
  end

  test "creates an authenticated background interaction with the generated Brief format" do
    stub_gemini(output_text: valid_brief.to_json)

    brief = GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en").brief

    assert_equal "Source title", brief.source_title
    assert_equal "Source channel", brief.source_channel
    assert_equal Date.new(2026, 8, 20), brief.published_on
    assert_equal "en", brief.output_language
    assert_requested :post, ENDPOINT do |request|
      body = JSON.parse(request.body)
      request.headers["X-Goog-Api-Key"] == "test-key" &&
        body["background"] == true &&
        body["model"] == "gemini-3.6-flash" &&
        body.dig("input", 0, "text").include?("source-faithful") &&
        body.dig("input", 0, "text").include?("attribution") &&
        body.dig("input", 0, "text").include?("uncertainty") &&
        body.dig("input", 1) == { "type" => "video", "uri" => SOURCE_URL } &&
        body.dig("response_format", 0, "mime_type") == "application/json"
    end
  end

  test "reads the final model output step when Gemini returns steps" do
    stub_gemini(body: {
      steps: [
        { type: "user_input", content: [ { type: "text", text: "Ignore this." } ] },
        { type: "model_output", content: [ { type: "text", text: valid_brief.to_json } ] }
      ]
    }.to_json)

    brief = GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "pl").brief

    assert_equal "Source title", brief.source_title
    assert_equal "pl", brief.output_language
  end

  test "maps an inaccessible source response to a terminal error" do
    stub_gemini(status: 400, body: { error: { message: "Video is unavailable." } }.to_json)

    error = assert_raises(GeminiAdapter::TerminalError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    assert_equal "Video is unavailable.", error.message
  end

  test "maps quota responses to retryable errors and honors Retry-After" do
    stub_gemini(
      status: 429,
      body: { error: { message: "Quota exceeded." } }.to_json,
      headers: { "Retry-After" => "47" }
    )

    error = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    assert_equal "Quota exceeded.", error.message
    assert_equal 47.0, error.retry_after_seconds
  end

  test "reads Gemini's retry delay from structured quota details" do
    stub_gemini(status: 429, body: {
      error: {
        message: "Quota exceeded.",
        details: [ { "@type" => "type.googleapis.com/google.rpc.RetryInfo", retryDelay: "47.5s" } ]
      }
    }.to_json)

    error = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    assert_equal 47.5, error.retry_after_seconds
  end

  test "reads Gemini's retry delay from its error message" do
    stub_gemini(
      status: 429,
      body: { error: { message: "Quota exceeded. Please retry in 53.5s." } }.to_json
    )

    error = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    assert_equal 53.5, error.retry_after_seconds
  end

  test "maps server errors and request timeouts to retryable failures" do
    stub_gemini(status: 503, body: { error: { message: "Try again later." } }.to_json)

    error = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end
    assert_equal "Try again later.", error.message

    stub_request(:post, ENDPOINT).to_timeout

    timeout = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end
    assert_match(/temporarily unavailable/i, timeout.message)
  end

  test "treats malformed provider output as a retryable failure" do
    stub_gemini(output_text: "not JSON")

    error = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    assert_match(/unreadable (Brief|interaction)/i, error.message)
  end

  test "treats a non-object provider response as a retryable failure" do
    stub_gemini(body: "[]")

    error = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    assert_equal GeminiAdapter::UNREADABLE_RESPONSE_MESSAGE, error.message
  end

  test "maps an unstructured server error response to a recoverable message" do
    stub_gemini(status: 500, body: { error: "unavailable" }.to_json)

    error = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    assert_equal "Gemini did not complete the analysis.", error.message
  end

  test "treats a missing output text as a retryable failure" do
    stub_gemini(body: { output_text: nil }.to_json)

    error = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    assert_equal GeminiAdapter::UNREADABLE_RESPONSE_MESSAGE, error.message
  end

  test "treats a structurally incomplete Brief as a retryable failure" do
    stub_gemini(output_text: valid_brief.merge(source_title: "").to_json)

    error = assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    assert_equal GeminiAdapter::INVALID_BRIEF_MESSAGE, error.message
  end

  private

  def stub_gemini(status: 200, body: nil, output_text: nil, headers: {})
    body ||= { id: "test-id", status: "completed", output_text: }.to_json
    parsed_body = JSON.parse(body)
    if parsed_body.is_a?(Hash)
      parsed_body["id"] ||= "test-id"
      parsed_body["status"] ||= "completed"
      body = parsed_body.to_json
    end
    stub_request(:post, ENDPOINT).to_return(
      status:,
      body:,
      headers: { "Content-Type" => "application/json" }.merge(headers)
    )
  end

  def valid_brief
    {
      source_title: "Source title",
      source_channel: "Source channel",
      published_on: "2026-08-20",
      duration_seconds: 600,
      content_markdown: "# Brief",
      structured_content: { sections: [ { heading: "Details", body: "Source details." } ] },
      key_conclusions: [ "One.", "Two.", "Three.", "Four.", "Five." ]
    }
  end
end
