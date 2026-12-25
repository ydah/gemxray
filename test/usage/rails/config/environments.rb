Rails.application.configure do
  config.lograge.enabled = true
  config.action_mailer.delivery_method = :letter_opener
  config.after_initialize { Bullet.enable = true }
  config.action_mailer.delivery_method = :postmark
  config.cache_store = :mem_cache_store
  config.cache_store = :redis_cache_store
  config.active_job.queue_adapter = :resque
  config.active_job.queue_adapter = :delayed_job
  config.active_job.queue_adapter = :good_job
  config.active_job.queue_adapter = :sucker_punch
  config.action_mailer.delivery_method = :mailgun
  config.action_mailer.delivery_method = :ses
  config.action_mailer.delivery_method = :ses_v2
  config.assets.js_compressor = :terser
end
