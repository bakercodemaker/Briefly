class AddGeminiInteractionToAnalysisRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :analysis_requests, :gemini_interaction_id, :string
    add_column :analysis_requests, :gemini_accepted_at, :datetime
    add_column :analysis_requests, :gemini_interaction_check_count, :integer, default: 0, null: false
  end
end
