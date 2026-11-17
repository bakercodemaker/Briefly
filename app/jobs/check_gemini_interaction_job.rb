class CheckGeminiInteractionJob < ApplicationJob
  FIRST_CHECK_DELAY = 5.seconds
  SECOND_CHECK_DELAY = 15.seconds
  REPEATING_CHECK_DELAY = 30.seconds
  PROCESSING_LIMIT = 10.minutes
  MAX_AUTOMATIC_RETRIES = 3
  OUTPUT_LANGUAGE = "en"
  TIMEOUT_MESSAGE = "Gemini did not complete the analysis within ten minutes. Please retry."

  def perform(analysis_request_id)
    analysis_request = AnalysisRequest.active.find_by(id: analysis_request_id)
    return unless analysis_request&.active_lifecycle? && analysis_request.gemini_interaction_id.present?

    interaction_id = analysis_request.gemini_interaction_id
    if deadline_reached?(analysis_request)
      fail_request(analysis_request, interaction_id, TIMEOUT_MESSAGE)
      return
    end

    interaction = gemini_adapter.get_interaction(
      interaction_id,
      source_url: analysis_request.source_url,
      output_language: OUTPUT_LANGUAGE
    )

    analysis_request.with_lock do
      return if analysis_request.archived? || !analysis_request.active_lifecycle? || analysis_request.gemini_interaction_id != interaction_id

      if deadline_reached?(analysis_request)
        analysis_request.mark_recoverable_failure!(TIMEOUT_MESSAGE)
        return
      end

      case interaction.status
      when "completed"
        complete_interaction(analysis_request, interaction)
      when "cancelled"
        analysis_request.update!(lifecycle_state: "cancelled", recoverable_failure: false, failure_message: nil, automatic_retry_count: 0)
      else
        if analysis_request.mark_gemini_active_status!(interaction.status)
          analysis_request.update!(failure_message: nil)
          schedule_next_check(analysis_request)
        else
          analysis_request.mark_recoverable_failure!(interaction.message.presence || "Gemini could not complete this analysis (#{interaction.status}).")
        end
      end
    end
  rescue GeminiAdapter::RetryableError => error
    retry_check(analysis_request, interaction_id, error) if analysis_request
  rescue GeminiAdapter::Error => error
    fail_request(analysis_request, interaction_id, error.message) if analysis_request
  end

  private

  def gemini_adapter
    Rails.configuration.x.gemini_adapter || GeminiAdapter.new
  end

  def deadline_reached?(analysis_request)
    analysis_request.gemini_accepted_at.blank? || Time.current >= analysis_request.gemini_accepted_at + PROCESSING_LIMIT
  end

  def schedule_next_check(analysis_request)
    delay = analysis_request.gemini_interaction_check_count.zero? ? SECOND_CHECK_DELAY : REPEATING_CHECK_DELAY
    analysis_request.update!(gemini_interaction_check_count: analysis_request.gemini_interaction_check_count + 1)
    schedule_within_deadline(analysis_request, delay)
  end

  def schedule_within_deadline(analysis_request, delay)
    remaining = (analysis_request.gemini_accepted_at + PROCESSING_LIMIT) - Time.current
    self.class.set(wait: [ delay.to_f, remaining ].min).perform_later(analysis_request.id)
  end

  def retry_check(analysis_request, interaction_id, error)
    analysis_request.with_lock do
      return if analysis_request.archived? || !analysis_request.active_lifecycle? || analysis_request.gemini_interaction_id != interaction_id

      if deadline_reached?(analysis_request)
        analysis_request.mark_recoverable_failure!(TIMEOUT_MESSAGE)
      elsif analysis_request.automatic_retry_count >= MAX_AUTOMATIC_RETRIES
        analysis_request.mark_recoverable_failure!(error.message)
      else
        analysis_request.update!(automatic_retry_count: analysis_request.automatic_retry_count + 1, failure_message: error.message)
        schedule_within_deadline(analysis_request, error.retry_after_seconds || REPEATING_CHECK_DELAY)
      end
    end
  end

  def complete_interaction(analysis_request, interaction)
    return if analysis_request.complete_with_brief!(generated_brief: interaction.brief, output_language: OUTPUT_LANGUAGE)

    analysis_request.mark_recoverable_failure!(GeminiAdapter::INVALID_BRIEF_MESSAGE)
  end

  def fail_request(analysis_request, interaction_id, message)
    analysis_request.with_lock do
      return if analysis_request.archived? || !analysis_request.active_lifecycle? || analysis_request.gemini_interaction_id != interaction_id

      analysis_request.mark_recoverable_failure!(message)
    end
  end
end
