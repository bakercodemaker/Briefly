require "test_helper"

class ArchiveGeminiInteractionTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  test "archiving an active interaction cancels provider work and ignores a late result" do
    adapter = ArchiveAdapter.new
    with_adapter(adapter) do
      post analysis_requests_path, params: { analysis_request: { source_url: "https://youtu.be/archiveTest" } }
      request = AnalysisRequest.last
      perform_enqueued_jobs(only: GenerateBriefJob)

      patch archive_analysis_request_path(request)
      follow_redirect!
      assert_select "p", "Analysis request archived."
      assert_select "li", text: /archiveTest/, count: 0
      assert_equal "cancelled", request.reload.lifecycle_state
      assert request.archived?

      perform_enqueued_jobs(only: CancelGeminiInteractionJob)
      assert_equal [ "interaction-archive" ], adapter.cancelled_ids
      CheckGeminiInteractionJob.perform_now(request.id)
      assert_empty adapter.checked_ids
      assert_nil request.reload.brief
      assert_not Brief.completed.exists?
    end
  end

  test "an interaction accepted after archive is cancelled" do
    adapter = ArchiveAdapter.new(archive_during_create: true)
    with_adapter(adapter) do
      post analysis_requests_path, params: { analysis_request: { source_url: "https://youtu.be/lateAcceptance" } }
      request = AnalysisRequest.last
      perform_enqueued_jobs(only: GenerateBriefJob)
      perform_enqueued_jobs(only: CancelGeminiInteractionJob)
      assert request.reload.archived?
      assert_equal "cancelled", request.lifecycle_state
      assert_equal [ "interaction-archive" ], adapter.cancelled_ids
      assert_nil request.brief
    end
  end

  test "a cancellation error does not undo archive" do
    adapter = ArchiveAdapter.new(cancel_error: GeminiAdapter::RetryableError.new("unavailable"))
    with_adapter(adapter) do
      post analysis_requests_path, params: { analysis_request: { source_url: "https://youtu.be/archiveError" } }
      request = AnalysisRequest.last
      perform_enqueued_jobs(only: GenerateBriefJob)
      patch archive_analysis_request_path(request)
      perform_enqueued_jobs(only: CancelGeminiInteractionJob)
      assert request.reload.archived?
      assert_equal "cancelled", request.lifecycle_state
    end
  end

  test "an in-flight result cannot create a Brief after archive" do
    adapter = ArchiveAdapter.new(archive_during_check: true)
    with_adapter(adapter) do
      post analysis_requests_path, params: { analysis_request: { source_url: "https://youtu.be/lateResult" } }
      request = AnalysisRequest.last
      perform_enqueued_jobs(only: GenerateBriefJob)
      CheckGeminiInteractionJob.perform_now(request.id)
      assert request.reload.archived?
      assert_equal "cancelled", request.lifecycle_state
      assert_nil request.brief
      assert_not Brief.completed.exists?
    end
  end

  private

  def with_adapter(adapter)
    previous = Rails.configuration.x.gemini_adapter
    Rails.configuration.x.gemini_adapter = adapter
    yield
  ensure
    Rails.configuration.x.gemini_adapter = previous
  end

  class ArchiveAdapter
    attr_reader :cancelled_ids, :checked_ids

    def initialize(cancel_error: nil, archive_during_check: false, archive_during_create: false)
      @cancelled_ids = []
      @checked_ids = []
      @cancel_error = cancel_error
      @archive_during_check = archive_during_check
      @archive_during_create = archive_during_create
    end

    def create_interaction(source_url:, output_language:)
      AnalysisRequest.find_by!(source_url:).archive! if @archive_during_create
      GeminiAdapter::Interaction.new(id: "interaction-archive", status: "queued")
    end

    def cancel_interaction(id)
      @cancelled_ids << id
      raise @cancel_error if @cancel_error
    end

    def get_interaction(id, source_url:, output_language:)
      @checked_ids << id
      AnalysisRequest.find_by!(source_url:).archive! if @archive_during_check
      brief = GeneratedBrief.new(source_url:, source_title: "Late result", source_channel: "Channel", published_on: Date.new(2026, 1, 1), duration_seconds: 60, output_language:, content_markdown: "Late", structured_content: { "sections" => [ { "heading" => "Late", "body" => "Late" } ] }, key_conclusions: [ "One", "Two", "Three", "Four", "Five" ])
      GeminiAdapter::Interaction.new(id:, status: "completed", brief:)
    end
  end
end
