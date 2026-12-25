require "axe-rspec"
require "capybara/email/rspec"
require "generator_spec"
require "machinist/active_record"
require "rr"
require "rspec/json_expectations"
require "rspec/retry"
require "rspec/wait"
require "webmock/rspec"
require "wisper/rspec/matchers"
require "test_prof/recipes/rspec/let_it_be"
class Home < SitePrism::Page
end
RSpec.configure do |config|
  config.include RSpec::RequestDescriber, type: :request
  config.include Rack::Test::Methods
  config.include Committee::Rails::Test::Methods
  config.include Mocktail::DSL
end
