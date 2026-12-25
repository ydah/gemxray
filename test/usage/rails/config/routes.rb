Rails.application.routes.draw do
  localized do
    resources :a
  end
  mount MaintenanceTasks::Engine => '/m'
  mount PgHero::Engine, at: 'p'
  mount Blazer::Engine, at: 'b'
  devise_for :users, controllers: { invitations: 'x' }
  mount GraphiQL::Rails::Engine, at: '/g'
end
