class CheckGeminiInteractionJob < ApplicationJob
  FIRST_CHECK_DELAY = 5.seconds
  SECOND_CHECK_DELAY = 15.seconds
  REPEATING_CHECK_DELAY = 30.seconds
  OUTPUT_LANGUAGE = "en"

  def perform(analysis_request_id)
    analysis_request = AnalysisRequest.active.find_by(id: analysis_request_id)
    return unless analysis_request&.active? && analysis_request.gemini_interaction_id.present?

    interaction = gemini_adapter.get_interaction(
      analysis_request.gemini_interaction_id,
      source_url: analysis_request.source_url,
      output_language: OUTPUT_LANGUAGE
    )

    analysis_request.with_lock do
      return unless analysis_request.active? && analysis_request.gemini_interaction_id == interaction.id

      case interaction.status
      when "queued"
        schedule_next_check(analysis_request, "queued")
      when "in_progress"
        schedule_next_check(analysis_request, "processing")
      when "completed"
        complete_interaction(analysis_request, interaction)
      when "cancelled"
        analysis_request.update!(lifecycle_state: "cancelled", recoverable_failure: false, failure_message: nil)
      else
        analysis_request.update!(
          lifecycle_state: "failed",
          recoverable_failure: true,
          failure_message: "Gemini could not complete this analysis (#{interaction.status})."
        )
      end
    end
  rescue GeminiAdapter::Error => error
    fail_request(analysis_request, error.message) if analysis_request
  end

  private

  def gemini_adapter
    Rails.configuration.x.gemini_adapter || GeminiAdapter.new
  end

  def schedule_next_check(analysis_request, lifecycle_state)
    delay = case analysis_request.gemini_interaction_check_count
    when 0 then SECOND_CHECK_DELAY
    else REPEATING_CHECK_DELAY
    end
    analysis_request.update!(
      lifecycle_state: lifecycle_state,
      gemini_interaction_check_count: analysis_request.gemini_interaction_check_count + 1
    )
    self.class.set(wait: delay).perform_later(analysis_request.id)
  end

  def complete_interaction(analysis_request, interaction)
    unless interaction.brief.is_a?(GeneratedBrief)
      return fail_request(analysis_request, GeminiAdapter::INVALID_BRIEF_MESSAGE)
    end

    analysis_request.create_brief!(interaction.brief.to_h.merge(source_url: analysis_request.source_url, output_language: OUTPUT_LANGUAGE))
    analysis_request.update!(lifecycle_state: "completed", recoverable_failure: false, failure_message: nil)
  end

  def fail_request(analysis_request, message)
    return unless analysis_request&.active?

    analysis_request.with_lock do
      return unless analysis_request.active?

      analysis_request.update!(lifecycle_state: "failed", recoverable_failure: true, failure_message: message)
    end
  end
end
