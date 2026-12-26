# frozen_string_literal: true

module GemXray
  class LicenseMatcher
    NOISE_WORDS = %w[the license version].freeze

    def match?(license, allowed_list)
      return false if allowed_list.empty?

      allowed_list.any? do |allowed|
        exact_match?(license, allowed) || fingerprint_match?(license, allowed)
      end
    end

    private

    def exact_match?(license, allowed)
      license.downcase.strip == allowed.downcase.strip
    end

    def fingerprint_match?(license, allowed)
      fingerprint(license) == fingerprint(allowed)
    end

    # The same for "Apache 2", "Apache License, Version 2.0", and "Apache-2.0", or for "3-clause BSD" and "BSD-3-Clause".
    def fingerprint(text)
      normalized = text.downcase.gsub(/v(?=\d)|\bv\b/, " ").gsub(/(\d)\.0\b/, '\1').gsub(/[^a-z0-9]/, " ")
      (normalized.split - NOISE_WORDS).uniq.sort
    end
  end
end
