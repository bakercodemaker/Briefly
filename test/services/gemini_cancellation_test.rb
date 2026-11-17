require "test_helper"

class GeminiCancellationTest < ActiveSupport::TestCase
  test "cancels a background interaction with an authenticated request" do
    previous_key = ENV["GEMINI_API_KEY"]
    ENV["GEMINI_API_KEY"] = "test-key"
    request = stub_request(:post, "https://generativelanguage.googleapis.com/v1beta/interactions/interaction-123/cancel")
      .with(headers: { "x-goog-api-key" => "test-key" })
      .to_return(status: 200, body: "{}")

    GeminiAdapter.new.cancel_interaction("interaction-123")
    assert_requested request
  ensure
    ENV["GEMINI_API_KEY"] = previous_key
  end
end
