Rails.application.configure do
  config.cache_store = :solid_cache_store
  config.active_job.queue_adapter = :solid_queue
  config.cache_store = :redis_store, 'redis://a'
  config.session_store :active_record_store, key: 'a'
  config.action_mailer.delivery_method = :letter_opener_web
  config.action_mailer.delivery_method = :sendgrid_actionmailer
  config.action_mailer.delivery_method = :mailjet_api
  config.active_job.queue_adapter = :que
  config.active_job.queue_adapter = :sneakers
  config.active_job.queue_adapter = :queue_classic
  config.action_mailer.delivery_method = :resend
  config.assets.css_compressor = :sassc
  config.action_mailer.delivery_method = :mailtrap
  config.action_mailer.delivery_method = :sparkpost
  config.active_job.queue_adapter = :good_job
  config.active_job.queue_adapter = :shoryuken
  config.active_job.queue_adapter = :backburner
end
