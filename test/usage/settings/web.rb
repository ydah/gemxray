class Web < Sinatra::Base
  get('/') { 1 }
  register Sinatra::Namespace
  register Sinatra::Flash
  use Rack::Flash
  use Rack::SslEnforcer
  use Rack::Protection
  use Rack::Cors
  use Rack::Timeout
  use Rack::MiniProfiler
  use Rack::Attack
  use Rack::CanonicalHost
  use Rack::Session::Cookie
  use Rack::Session::Moneta
  use Warden::Manager
end
