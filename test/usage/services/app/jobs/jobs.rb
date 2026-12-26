class ConsumeJob < Karafka::BaseConsumer
end
class ViewsConsumer < Racecar::Consumer
end
class HutchConsumer
  include Hutch::Consumer
end
class ScheduledWorker
  include Sidekiq::Job
  include Sidekiq::Status::Worker
  sidekiq_options lock: :until_executed
end
