class CheckGeminiInteractionJob < ApplicationJob
  FIRST_CHECK_DELAY = 5.seconds
  SECOND_CHECK_DELAY = 15.seconds
  REPEATING_CHECK_DELAY = 30.seconds
  OUTPUT_LANGUAGE = "en"

  def perform(analysis_request_id)
    analysis_request = AnalysisRequest.active.find_by(id: analysis_request_id)
    return unless analysis_request&.active_lifecycle? && analysis_request.gemini_interaction_id.present?

    interaction = gemini_adapter.get_interaction(
      analysis_request.gemini_interaction_id,
      source_url: analysis_request.source_url,
      output_language: OUTPUT_LANGUAGE
    )

    analysis_request.with_lock do
      return unless analysis_request.active_lifecycle? && analysis_request.gemini_interaction_id == interaction.id

      case interaction.status
      when "completed"
        complete_interaction(analysis_request, interaction)
      when "cancelled"
        analysis_request.update!(lifecycle_state: "cancelled", recoverable_failure: false, failure_message: nil)
      else
        if analysis_request.mark_gemini_active_status!(interaction.status)
          schedule_next_check(analysis_request)
        else
          analysis_request.update!(
            lifecycle_state: "failed",
            recoverable_failure: true,
            failure_message: "Gemini could not complete this analysis (#{interaction.status})."
          )
        end
      end
    end
  rescue GeminiAdapter::Error => error
    fail_request(analysis_request, error.message) if analysis_request
  end

  private

  def gemini_adapter
    Rails.configuration.x.gemini_adapter || GeminiAdapter.new
  end

  def schedule_next_check(analysis_request)
    delay = case analysis_request.gemini_interaction_check_count
    when 0 then SECOND_CHECK_DELAY
    else REPEATING_CHECK_DELAY
    end
    analysis_request.update!(gemini_interaction_check_count: analysis_request.gemini_interaction_check_count + 1)
    self.class.set(wait: delay).perform_later(analysis_request.id)
  end

  def complete_interaction(analysis_request, interaction)
    return if analysis_request.complete_with_brief!(generated_brief: interaction.brief, output_language: OUTPUT_LANGUAGE)

    analysis_request.update!(
      lifecycle_state: "failed",
      recoverable_failure: true,
      failure_message: GeminiAdapter::INVALID_BRIEF_MESSAGE
    )
  end

  def fail_request(analysis_request, message)
    return unless analysis_request&.active_lifecycle?

    analysis_request.with_lock do
      return unless analysis_request.active_lifecycle?

      analysis_request.update!(lifecycle_state: "failed", recoverable_failure: true, failure_message: message)
    end
  end
end
