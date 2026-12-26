module Clockwork
  every(1.hour, "sync") { SyncJob.perform_later }
end
