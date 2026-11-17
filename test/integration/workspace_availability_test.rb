require "test_helper"

class WorkspaceAvailabilityTest < ActionDispatch::IntegrationTest
  test "the workspace opens directly without an access screen" do
    get "/"

    assert_response :success
    assert_select "h1", "Read with focus."
    assert_select "form[action='/analysis_requests']"
    assert_select "a[href='/access']", count: 0
    assert_select "button", text: /lock workspace/i, count: 0
  end
end
