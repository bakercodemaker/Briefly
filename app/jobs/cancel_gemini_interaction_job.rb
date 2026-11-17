class CancelGeminiInteractionJob < ApplicationJob
  def perform(interaction_id)
    (Rails.configuration.x.gemini_adapter || GeminiAdapter.new).cancel_interaction(interaction_id)
  rescue GeminiAdapter::Error => error
    Rails.logger.warn("gemini.cancellation_failed interaction_id=#{interaction_id} error_class=#{error.class}")
  end
end
