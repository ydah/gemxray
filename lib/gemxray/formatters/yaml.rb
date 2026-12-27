# frozen_string_literal: true

require "json"
require "yaml"

module GemXray
  module Formatters
    class Yaml
      # Only Ruby understands the symbols of Ruby, so the names become plain text, as in JSON.
      def self.dump(data)
        ::YAML.dump(::JSON.parse(::JSON.generate(data)))
      end

      def render(report)
        self.class.dump(report.to_h)
      end
    end
  end
end
