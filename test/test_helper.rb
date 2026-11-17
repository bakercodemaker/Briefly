ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"
require "webmock/minitest"

ENV["GEMINI_API_KEY"] = "test-key"
WebMock.disable_net_connect!(allow_localhost: true)

module BriefTestHelper
  def create_completed_brief(source_title:, source_channel:, source_url: nil, output_language: "pl", created_at: nil)
    source_url ||= "https://www.youtube.com/watch?v=#{source_title.parameterize}"
    analysis_request = AnalysisRequest.create!(source_url:)
    analysis_request.update!(lifecycle_state: "completed")

    attributes = {
      analysis_request:,
      source_url:,
      source_title:,
      source_channel:,
      published_on: Date.new(2026, 8, 1),
      duration_seconds: 600,
      output_language:,
      content_markdown: "# #{source_title}",
      structured_content: { "sections" => [ { "heading" => "Details", "body" => "Source details." } ] },
      key_conclusions: [ "One.", "Two.", "Three.", "Four.", "Five." ]
    }
    attributes.merge!(created_at:, updated_at: created_at) if created_at

    Brief.create!(attributes)
  end
end

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...
  end
end

class ActionDispatch::IntegrationTest
  include BriefTestHelper
end
