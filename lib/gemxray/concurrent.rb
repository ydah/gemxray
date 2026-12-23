# frozen_string_literal: true

module GemXray
  module Concurrent
    CONCURRENCY = 8

    private

    # Lookups mostly wait for the network, so they overlap while the results keep the order of +items+.
    def concurrent_filter_map(items)
      queue = Queue.new
      items.each_with_index { |item, index| queue << [item, index] }
      queue.close
      results = Array.new(items.length)
      workers = Array.new([CONCURRENCY, items.length].min) do
        Thread.new do
          Thread.current.report_on_exception = false
          while (item, index = queue.pop)
            results[index] = yield item
          end
        end
      end
      workers.each(&:join)
      results.compact
    end
  end
end
