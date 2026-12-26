Sidekiq.configure_server { |config| Sidekiq::Status.configure_server_middleware config }
SidekiqUniqueJobs.configure { |config| config.enabled = true }
Sentry.init { |config| config.dsn = ENV["SENTRY_DSN"] }
Honeybadger.configure { |config| config.api_key = "a" }
Rollbar.configure { |config| config.access_token = "a" }
Bugsnag.configure { |config| config.api_key = "a" }
Airbrake.configure { |config| config.project_id = 1 }
OpenTelemetry::SDK.configure { |c| c.use_all }
LogStashLogger = LogStash::Event.new("a" => 1)
SemanticLogger.default_level = :info
Yabeda.configure { counter :a }
Prometheus::Client.registry
PrometheusExporter::Client.default
StatsD.increment("a")
Datadog::Statsd.new("localhost", 8125)
OnlineMigrations.configure { |config| config.start_after = 1 }
Flipper.configure { |config| config.adapter { Flipper::Adapters::ActiveRecord.new } }
$rollout = Rollout.new(Redis.new)
Unleash.configure { |config| config.app_name = "a" }
AhoyEmail.api = true
Rails.application.config.middleware.insert_before(0, Rack::Rewrite) { r301 "/a", "/b" }
Rails.application.config.middleware.use(Rack::Tracker) { handler :google_analytics, tracker: "U" }
Alba.backend = :oj
ActiveModelSerializers.config.adapter = :json_api
Doorkeeper.configure { orm :active_record }
Doorkeeper::OpenidConnect.configure { issuer "a" }
JWTSessions.encryption_key = "a"
Knock.setup { |config| config.token_lifetime = 1.day }
Devise.setup { |config| config.jwt { |jwt| jwt.secret = "a" }; config.omniauth :google_oauth2, "a", "b" }
DeviseTokenAuth.setup { |config| config.change_headers_on_each_request = false }
InertiaRails.configure { |config| config.version = "1" }
ReactOnRails.configure { |config| config.server_bundle_js_file = "a.js" }
CableReady.configure { |config| config.on_failed_sanity_checks = :ignore }
StimulusReflex.configure { |config| config.logger = Rails.logger }
RedisClient.config(host: "a").new_pool
MeiliSearch::Rails.configuration = { meilisearch_url: "a" }
AlgoliaSearch.configuration = { application_id: "a" }
Elasticsearch::Model.client = Elasticsearch::Client.new
OpenSearch::Client.new
ApiPagination.configure { |config| config.page_header = "a" }
Stripe.api_key = "a"
Pay.setup { |config| config.business_name = "a" }
PayPal::SDK.load("config/paypal.yml", Rails.env)
RailsAdmin.config { |config| config.authorize_with :pundit }
Avo.configure { |config| config.root_path = "/avo" }
Trestle.configure { |config| config.site_title = "a" }
Grover.configure { |config| config.options = {} }
Truemail.configure { |config| config.verifier_email = "a" }
Apartment.configure { |config| config.excluded_models = %w[User] }
Merit.setup { |config| config.orm = :active_record }
Commontator.configure { |config| config.current_user_proc = nil }
Thredded.user_class = "User"
Rswag::Ui.configure { |c| c.swagger_endpoint "/a", "b" }
Rswag::Api.configure { |c| c.swagger_root = "a" }
ViteRuby.digest
Resque::Scheduler.dynamic = true
