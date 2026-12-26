module Dream
  module Signals
    module Text
      MAX_LENGTH = 2000
      CUT_SUFFIX = ' [cut]'
      REDACTED = '[redacted]'

      SECRET_PATTERNS = [
        [/-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\z)/m, REDACTED],
        [/(https?:\/\/[^\/\s:@]+:)[^\/\s@]+@/, "\\1#{REDACTED}@"],
        [/(\bauthorization\s*[:=]\s*)(?:(?:bearer|basic|token)\s+)?[^\s,;]+/i, "\\1#{REDACTED}"],
        [/(\bbearer\s+)[A-Za-z0-9._~+\/-]{12,}=*/i, "\\1#{REDACTED}"],
        [/(\b(?:api[_-]?key|access[_-]?token|refresh[_-]?token|auth[_-]?token|client[_-]?secret|private[_-]?key|password|passwd|secret|token)\b\s*[:=]\s*)(?:"[^"]*"|'[^']*'|[^\s,;]+)/i, "\\1#{REDACTED}"],
        [/\bsk-[A-Za-z0-9_-]{12,}\b/, REDACTED],
        [/\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{16,}\b/, REDACTED],
        [/\bgithub_pat_[A-Za-z0-9_]{20,}\b/, REDACTED],
        [/\bAKIA[0-9A-Z]{16}\b/, REDACTED],
        [/\bxox[abprs]-[A-Za-z0-9-]{10,}\b/, REDACTED],
        [/\bAIza[0-9A-Za-z_-]{20,}\b/, REDACTED],
        [/\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b/, REDACTED]
      ].freeze

      module_function

      def clean(value, limit = MAX_LENGTH)
        text = value.to_s.dup
        text.force_encoding(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
        text = text.scrub('?') unless text.valid_encoding?
        SECRET_PATTERNS.each { |pattern, replacement| text = text.gsub(pattern, replacement) }
        text = text.gsub(/\e\[[0-9;?]*[ -\/]*[@-~]/, ' ')
        text = text.gsub(/[[:cntrl:]]/, ' ')
        text = text.gsub(/[[:space:]]+/, ' ').strip
        if limit && text.length > limit
          room = [limit - CUT_SUFFIX.length, 0].max
          text = text[0, room].rstrip + CUT_SUFFIX
        end
        text
      end
    end
  end
end
