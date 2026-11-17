require "test_helper"

class GeminiFailureRecoveryTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  class Adapter
    attr_accessor :create_error, :results
    attr_reader :submissions, :checks

    def initialize
      @submissions = 0
      @checks = []
      @results = []
    end

    def create_interaction(source_url:, output_language:)
      @submissions += 1
      raise create_error if create_error
      GeminiAdapter::Interaction.new(id: "accepted", status: "queued")
    end

    def get_interaction(id, source_url:, output_language:)
      @checks << id
      result = results.shift || GeminiAdapter::Interaction.new(id:, status: "in_progress")
      raise result if result.is_a?(Exception)
      result
    end
  end

  setup do
    @adapter = Adapter.new
    @previous_adapter = Rails.configuration.x.gemini_adapter
    Rails.configuration.x.gemini_adapter = @adapter
  end

  teardown do
    Rails.configuration.x.gemini_adapter = @previous_adapter
  end

  test "a submission timeout requires manual retry and releases capacity" do
    @adapter.create_error = GeminiAdapter::SubmissionTimeout.new("Submission timed out")
    post "/analysis_requests", params: { analysis_request: { source_url: "https://youtu.be/example" } }
    perform_enqueued_jobs(only: GenerateBriefJob)
    request = AnalysisRequest.last.reload
    assert request.recoverable_failure?
    assert_equal 1, @adapter.submissions
    get "/workspace"
    assert_select "p", /Submission timed out/
    assert_select "form[action=?]", retry_analysis_request_path(request)
    assert_difference("AnalysisRequest.count") do
      post "/analysis_requests", params: { analysis_request: { source_url: "https://youtu.be/another" } }
    end
  end

  test "status errors retry the same interaction with visible progress and stop at the deadline" do
    post "/analysis_requests", params: { analysis_request: { source_url: "https://youtu.be/example" } }
    perform_enqueued_jobs(only: GenerateBriefJob)
    request = AnalysisRequest.last
    @adapter.results = [ GeminiAdapter::RetryableError.new("Please wait", retry_after_seconds: 47) ]
    CheckGeminiInteractionJob.perform_now(request.id)
    assert_equal "accepted", request.reload.gemini_interaction_id
    get "/workspace"
    assert_select "p", /retry.*1.*3/i
    job = enqueued_jobs.reverse.find { |entry| entry[:job] == CheckGeminiInteractionJob }
    assert_in_delta 47, job[:at] - Time.current.to_f, 1
    travel_to(request.gemini_accepted_at + 10.minutes + 1.second) do
      CheckGeminiInteractionJob.perform_now(request.id)
      assert request.reload.recoverable_failure?
      assert_equal [ "accepted" ], @adapter.checks
    end
  end
  test "status retries are bounded and manual retry starts a fresh interaction" do
    post "/analysis_requests", params: { analysis_request: { source_url: "https://youtu.be/example" } }
    perform_enqueued_jobs(only: GenerateBriefJob)
    request = AnalysisRequest.last
    @adapter.results = Array.new(4) { GeminiAdapter::RetryableError.new("Temporary error") }
    4.times { CheckGeminiInteractionJob.perform_now(request.id) }
    assert request.reload.recoverable_failure?
    assert_equal [ "accepted" ] * 4, @adapter.checks
    post retry_analysis_request_path(request)
    assert_equal 0, request.reload.automatic_retry_count
    assert_nil request.gemini_interaction_id
    perform_enqueued_jobs(only: GenerateBriefJob)
    assert_equal 2, @adapter.submissions
  end

  test "provider failure messages and unknown statuses are visible" do
    post "/analysis_requests", params: { analysis_request: { source_url: "https://youtu.be/example" } }
    perform_enqueued_jobs(only: GenerateBriefJob)
    request = AnalysisRequest.last
    @adapter.results = [ GeminiAdapter::Interaction.new(id: "accepted", status: "failed", message: "Provider budget exhausted") ]
    CheckGeminiInteractionJob.perform_now(request.id)
    assert request.reload.recoverable_failure?
    get "/workspace"
    assert_select "p", /Provider budget exhausted/
    post retry_analysis_request_path(request)
    perform_enqueued_jobs(only: GenerateBriefJob)
    @adapter.results = [ GeminiAdapter::Interaction.new(id: "accepted", status: "unexpected") ]
    CheckGeminiInteractionJob.perform_now(request.id)
    assert request.reload.recoverable_failure?
    assert_match(/unexpected/, request.failure_message)
  end
  test "an ambiguous submission response fails without automatically resubmitting" do
    @adapter.create_error = GeminiAdapter::SubmissionResponseError.new("Unreadable response", interaction_id: "accepted")
    post "/analysis_requests", params: { analysis_request: { source_url: "https://youtu.be/example" } }
    perform_enqueued_jobs(only: GenerateBriefJob)
    request = AnalysisRequest.last.reload
    assert request.recoverable_failure?
    assert_equal "accepted", request.gemini_interaction_id
    assert_equal 1, @adapter.submissions
    assert_no_enqueued_jobs(only: GenerateBriefJob)
  end

  test "a late error from an old status check does not fail a new interaction" do
    post "/analysis_requests", params: { analysis_request: { source_url: "https://youtu.be/example" } }
    perform_enqueued_jobs(only: GenerateBriefJob)
    request = AnalysisRequest.last
    @adapter.define_singleton_method(:get_interaction) do |id, source_url:, output_language:|
      request = AnalysisRequest.find_by!(source_url:)
      request.update!(lifecycle_state: "failed", recoverable_failure: true)
      request.retry_after_recoverable_failure!
      request.update!(lifecycle_state: "processing", gemini_interaction_id: "new-interaction", gemini_accepted_at: Time.current)
      raise GeminiAdapter::TerminalError, "Old interaction failed"
    end
    CheckGeminiInteractionJob.perform_now(request.id)
    assert_equal "processing", request.reload.lifecycle_state
    assert_equal "new-interaction", request.gemini_interaction_id
    assert_nil request.failure_message
  end
end
