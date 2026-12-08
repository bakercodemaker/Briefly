require "test_helper"

class ActiveStorageConfigurationTest < ActiveSupport::TestCase
  test "the test Active Storage service is configured" do
    assert_instance_of ActiveStorage::Service::DiskService, ActiveStorage::Blob.service
  end
end
