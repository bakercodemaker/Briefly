class AnalysisRequest < ApplicationRecord
  has_one :brief, dependent: :destroy
  LIFECYCLE_STATES = %w[queued processing completed failed cancelled].freeze
  MAX_ACTIVE_REQUESTS = 1
  YOUTUBE_HOSTS = %w[youtube.com www.youtube.com m.youtube.com youtu.be].freeze

  validates :source_url, presence: true
  validates :lifecycle_state, inclusion: { in: LIFECYCLE_STATES }
  validate :source_url_is_a_public_youtube_video
  before_validation :assign_active_slot

  scope :active, -> { where(archived_at: nil) }
  scope :newest_first, -> { order(created_at: :desc) }

  def self.at_active_capacity?
    active.where(lifecycle_state: %w[queued processing]).count >= MAX_ACTIVE_REQUESTS
  end

  def self.reserve_active_request_slot
    transaction { yield }
  rescue ActiveRecord::RecordNotUnique
    false
  end

  def archived?
    archived_at.present?
  end

  def display_title
    brief&.source_title || source_url
  end

  def archive!
    with_lock do
      return if archived?

      interaction_to_cancel = gemini_interaction_id if cancellable?
      update!(
        archived_at: Time.current,
        lifecycle_state: cancellable? ? "cancelled" : lifecycle_state,
        recoverable_failure: false,
        failure_message: nil
      )
      CancelGeminiInteractionJob.perform_later(interaction_to_cancel) if interaction_to_cancel.present?
    end
  end

  def recoverable_failure?
    failed? && recoverable_failure
  end

  def failed?
    lifecycle_state == "failed"
  end

  def active_lifecycle?
    lifecycle_state.in?(%w[queued processing])
  end

  def mark_gemini_active_status!(status)
    state = { "queued" => "queued", "in_progress" => "processing" }[status]
    return false unless state

    update!(lifecycle_state: state)
    true
  end

  def complete_with_brief!(generated_brief:, output_language:)
    return false unless generated_brief.is_a?(GeneratedBrief)

    create_brief!(generated_brief.to_h.merge(source_url:, output_language:))
    update!(lifecycle_state: "completed", recoverable_failure: false, failure_message: nil, automatic_retry_count: 0)
    true
  end

  def mark_recoverable_failure!(message)
    update!(lifecycle_state: "failed", recoverable_failure: true, failure_message: message)
  end

  def cancellable?
    lifecycle_state.in?(%w[queued processing])
  end

  def assign_active_slot
    # The unique index permits exactly one queued or processing request.
    self.active_slot = !archived? && lifecycle_state.in?(%w[queued processing]) ? 1 : nil
  end

  def retry_after_recoverable_failure!
    with_lock do
      return false if archived? || !recoverable_failure?

      update!(
        lifecycle_state: "queued",
        automatic_retry_count: 0,
        recoverable_failure: false,
        failure_message: nil,
        gemini_interaction_id: nil,
        gemini_accepted_at: nil,
        gemini_interaction_check_count: 0
      )
      true
    end
  end

  private

  def source_url_is_a_public_youtube_video
    uri = URI.parse(source_url.to_s)

    unless uri.is_a?(URI::HTTP) && YOUTUBE_HOSTS.include?(uri.host&.downcase) && youtube_video_path?(uri)
      add_source_url_error
    end
  rescue URI::InvalidURIError
    add_source_url_error
  end

  def youtube_video_path?(uri)
    return uri.path.match?(%r{\A/[^/]+\z}) if uri.host&.downcase == "youtu.be"

    (uri.path == "/watch" && uri.query.to_s.split("&").any? { |parameter| parameter.match?(/\Av=.+/) }) ||
      uri.path.match?(%r{\A/(shorts|embed|live)/[^/]+\z})
  end

  def add_source_url_error
    errors.add(:source_url, "Enter a public YouTube video URL.")
  end
end
