require "test_helper"

class LocalRuntimeConfigurationTest < ActiveSupport::TestCase
  test "README presents the native local runtime" do
    readme = Rails.root.join("README.md").read

    assert_match(/Ruby on Rails/i, readme)
    assert_match(/stores its data in SQLite/i, readme)
    assert_match(/bin\/jobs start/, readme)
    assert_match(/GEMINI_API_KEY/, readme)
    assert_match(/bin\/dev/, readme)
    assert_match(/docs\/screenshots\/completed-brief\.png/, readme)
    assert_match(/docs\/LEARNING_GUIDE\.md/, readme)
    assert_match(/flowchart LR/, readme)
    assert_match(/docker compose/i, readme)
    assert_match(/\.github\/workflows\/ci\.yml/, readme)
    assert_match(/Actions/, readme)
    assert_no_match(/\bRender\b|\bNeon\b|DATABASE_URL/i, readme)
  end
end
