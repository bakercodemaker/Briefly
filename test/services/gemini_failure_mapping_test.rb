require "test_helper"

class GeminiFailureMappingTest < ActiveSupport::TestCase
  ENDPOINT = "https://generativelanguage.googleapis.com/v1beta/interactions"
  SOURCE_URL = "https://youtu.be/example"

  test "a read timeout on submission is distinguished from a temporary status error" do
    stub_request(:post, ENDPOINT).to_raise(Net::ReadTimeout)
    assert_raises(GeminiAdapter::SubmissionTimeout) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end

    stub_request(:get, "#{ENDPOINT}/accepted").to_raise(Net::ReadTimeout)
    assert_raises(GeminiAdapter::RetryableError) do
      GeminiAdapter.new.get_interaction("accepted", source_url: SOURCE_URL, output_language: "en")
    end
  end

  test "a provider failure retains the provider explanation" do
    stub_request(:get, "#{ENDPOINT}/accepted").to_return(
      status: 200, body: { id: "accepted", status: "failed", error: { message: "Provider stopped work" } }.to_json
    )
    interaction = GeminiAdapter.new.get_interaction("accepted", source_url: SOURCE_URL, output_language: "en")
    assert_equal "Provider stopped work", interaction.message
  end

  test "a failed interaction retains the explanation from the errors array" do
    stub_request(:get, "#{ENDPOINT}/accepted").to_return(
      status: 200, body: { id: "accepted", status: "failed", errors: [ { message: "There was a problem processing your request.", code: "INTERNAL" } ] }.to_json
    )

    interaction = GeminiAdapter.new.get_interaction("accepted", source_url: SOURCE_URL, output_language: "en")
    assert_equal "There was a problem processing your request.", interaction.message
  end
  test "malformed successful submissions preserve an available interaction ID" do
    stub_request(:post, ENDPOINT).to_return(status: 200, body: { id: "accepted" }.to_json)
    error = assert_raises(GeminiAdapter::SubmissionResponseError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end
    assert_equal "accepted", error.interaction_id

    stub_request(:post, ENDPOINT).to_return(status: 200, body: "not json")
    error = assert_raises(GeminiAdapter::SubmissionResponseError) do
      GeminiAdapter.new.create_interaction(source_url: SOURCE_URL, output_language: "en")
    end
    assert_nil error.interaction_id
  end
end
