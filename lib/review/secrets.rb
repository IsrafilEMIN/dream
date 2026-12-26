module Dream
  module Review
    module Secrets
      PATTERNS = [
        /gh[pousr]_[A-Za-z0-9]{20,}/i,
        /github_pat_[A-Za-z0-9_]{20,}/i,
        /(?:^|[^A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}/i,
        /xox[abprs]-[A-Za-z0-9-]{10,}/i,
        /A[KS]IA[0-9A-Z]{16}/i,
        /AIza[0-9A-Za-z_-]{35}/i,
        /npm_[A-Za-z0-9]{20,}/i,
        /glpat-[A-Za-z0-9_-]{20,}/i,
        /(?:password|passwd|secret|token|api[_-]?key)["']?\s*[:=]\s*\S+/i,
        /\bBearer\s+[\w.~+\/=-]{8,}/i,
        /-----BEGIN [A-Z ]*PRIVATE KEY-----/i,
        /-----BEGIN PGP PRIVATE KEY BLOCK-----/i,
        /eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/i
      ].freeze

      module_function

      def hit?(text)
        return false unless text.is_a?(String)
        scan = text.valid_encoding? ? text : text.scrub
        PATTERNS.any? { |pattern| pattern.match?(scan) }
      end

      def scan_value!(value, where)
        case value
        when String
          raise Dream::Error.new(2, "the report contains secret-looking text in #{where}") if hit?(value)
        when Array
          value.each_with_index { |item, index| scan_value!(item, "#{where}[#{index}]") }
        when Hash
          value.each do |key, item|
            if key.is_a?(String) && hit?(key)
              raise Dream::Error.new(2, "the report contains secret-looking text in #{where}")
            end
            scan_value!(item, where)
          end
        end
      end

      def scan_report!(report)
        return unless report.is_a?(Hash)
        %w[lessons proposals facts skipped].each do |section|
          items = report[section]
          next unless items.is_a?(Array)
          items.each_with_index { |item, index| scan_value!(item, "#{section}[#{index}]") }
        end
      end
    end
  end
end
