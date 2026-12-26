Rails.application.routes.draw do
  mount MissionControl::Jobs::Engine, at: "/jobs"
  mount Flipper::UI.app(Flipper), at: "/flipper"
  mount Rswag::Ui::Engine => "/api-docs"
  mount Rswag::Api::Engine => "/api-docs"
  mount Lookbook::Engine, at: "/lookbook"
  mount Motor::Admin => "/motor_admin"
  mount RailsAdmin::Engine => "/admin", as: "rails_admin"
  mount Avo::Engine, at: Avo.configuration.root_path
  mount Commontator::Engine => "/commontator"
  mount Thredded::Engine => "/forum"
  mount API::Base, at: "/"
  use_doorkeeper
  use_doorkeeper_openid_connect
  mount_devise_token_auth_for "User", at: "auth"
  ActiveAdmin.routes(self)
end
