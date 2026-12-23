require "test_helper"

class FrameworkDefaultsTest < ActiveSupport::TestCase
  test "loads Rails 8.1 API framework defaults on boot" do
    config = Rails.application.config

    assert_equal !Rails.env.local?, config.yjit
    assert_equal false, config.action_controller.escape_json_responses
    assert_equal false, config.active_support.escape_js_separators_in_json
    assert_equal :raise, config.action_controller.action_on_path_relative_redirect
    assert_equal true, config.active_record.raise_on_missing_required_finder_order_columns
  end
end
