# frozen_string_literal: true

module GemXray
  class LicenseMatcher
    NOISE_WORDS = %w[the license version gnu].freeze
    # Other names, in this order.
    SYNONYMS = {
      /\bexpat\b/ => "mit", /\basl\b/ => "apache", /\bruby's\b/ => "ruby", /\b(?:creative commons zero|cc0)\b(?:[- ]v?1\.0 universal)?/ => "cc0-1.0",
      /\bmozilla public\b/ => "mpl", /\beclipse public\b/ => "epl",
      /\blesser general public\b/ => "lgpl", /\baffero general public\b/ => "agpl", /\bgeneral public\b/ => "gpl",
      /"new" or "revised"/ => "", /\b(?:new|revised|modified) bsd\b/ => "bsd-3-clause", /\b(?:simplified bsd|freebsd)\b/ => "bsd-2-clause",
      # SPDX replaced "GPL-2.0" with "GPL-2.0-only", and "GPL-2.0+" with "GPL-2.0-or-later".
      /(?<=\d)[- ]only\b/ => "", /(?<=\d)\+/ => "-or-later"
    }.freeze
    # "(MIT OR GPL-2.0) AND Ruby"
    GROUP_PATTERN = /\(([^()]*\s(?:or|and)\s[^()]*)\)/i.freeze
    # Stands for a group that is fine. No license can have this name.
    PERMITTED = "\0"

    def match?(license, allowed_list)
      return true if listed?(license, allowed_list)

      expression = license.delete(PERMITTED)
      while expression.sub!(GROUP_PATTERN) { permitted?(Regexp.last_match(1), allowed_list) ? PERMITTED : " denied " }
        # Each round replaces an innermost group with its result.
      end
      permitted?(expression, allowed_list)
    end

    private

    # "AND" binds more tightly than "OR". With "MIT/Ruby", it is not clear what the author means, so both count.
    def permitted?(expression, allowed_list)
      expression.split(/\sor\s/i).any? do |choice|
        names = choice.split(%r{\sand\s|/}i)
        names.any? && names.all? { |name| name.delete("() ") == PERMITTED || listed?(name, allowed_list) }
      end
    end

    def listed?(license, allowed_list)
      allowed_list.any? { |allowed| fingerprint(license) == fingerprint(allowed) }
    end

    # The same for "Apache 2", "Apache License, Version 2.0", and "Apache-2.0", or for "3-clause BSD" and "BSD-3-Clause".
    def fingerprint(text)
      renamed = SYNONYMS.reduce(text.downcase) { |name, (pattern, replacement)| name.gsub(pattern, replacement) }
      # A version stays one word, because "1.1" is not "1.0", and "1.2" is not "2.1".
      normalized = renamed.gsub(/v(?=\d)|\bv\b|(?<=gpl)(?=\d)/, " ").gsub(/\d+(?:\.\d+)+/) { |version| version.sub(/(?:\.0)+\z/, "").tr(".", "p") }
                          .gsub(/[^a-z0-9]/, " ")
      words = normalized.split.uniq.sort
      (words - NOISE_WORDS).then { |telling| telling.empty? ? words : telling }
    end
  end
end
