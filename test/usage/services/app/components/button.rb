class Button < ViewComponent::Base
  include ViewComponentContrib::StyleVariants
end
class Card < Phlex::HTML
  include Phlex::Rails::Helpers::LinkTo
end
