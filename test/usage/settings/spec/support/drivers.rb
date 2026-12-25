RSpec.configure do |c|
  c.before { driven_by(:cuprite) }
  c.before { driven_by :apparition }
  Capybara.javascript_driver = :poltergeist
  Capybara.default_driver = :playwright
end
