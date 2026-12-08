require "test_helper"

class SolidQueueTransactionTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "accepted interaction and its status check commit together" do
    original_adapter = ActiveJob::Base.queue_adapter
    original_gemini = Rails.configuration.x.gemini_adapter
    ActiveJob::Base.queue_adapter = :solid_queue
    Rails.configuration.x.gemini_adapter = Object.new.tap do |adapter|
      adapter.define_singleton_method(:create_interaction) do |**|
        GeminiAdapter::Interaction.new(id: "test-interaction", status: "in_progress")
      end
    end
    request = AnalysisRequest.create!(source_url: "https://youtu.be/transaction-test")
    GenerateBriefJob.perform_now(request.id)
    assert_equal "test-interaction", request.reload.gemini_interaction_id
    assert SolidQueue::Job.where(class_name: "CheckGeminiInteractionJob").any? { |job| job.arguments["arguments"] == [ request.id ] }
  ensure
    SolidQueue::Job.where(class_name: "CheckGeminiInteractionJob").each { |job| job.destroy! if job.arguments["arguments"] == [ request&.id ] }
    request&.destroy!
    ActiveJob::Base.queue_adapter = original_adapter
    Rails.configuration.x.gemini_adapter = original_gemini
  end
  test "rolling back the request also rolls back its queued check" do
    original_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :solid_queue
    request = AnalysisRequest.create!(source_url: "https://youtu.be/rollback-test")
    AnalysisRequest.transaction do
      request.update!(gemini_interaction_id: "rollback-id")
      CheckGeminiInteractionJob.set(wait: 5.seconds).perform_later(request.id)
      raise ActiveRecord::Rollback
    end
    assert_nil request.reload.gemini_interaction_id
    refute SolidQueue::Job.where(class_name: "CheckGeminiInteractionJob").any? { |job| job.arguments["arguments"] == [ request.id ] }
  ensure
    request&.destroy!
    ActiveJob::Base.queue_adapter = original_adapter
  end
end
