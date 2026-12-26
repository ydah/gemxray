module API
  class Base < Grape::API
    add_swagger_documentation
    get(:a) { present Item.first, with: ItemEntity }
  end
  class ItemEntity < Grape::Entity
    expose :id
  end
end
class ItemsController < ApplicationController
  include Hotwire::Livereload
  def index
    paginate json: Item.all
  end
  def show
    render inertia: "Item"
  end
end
