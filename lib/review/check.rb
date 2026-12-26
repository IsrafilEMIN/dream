module Dream
  module Review
    module Check
      BASE_REV = /\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/.freeze
      PROPOSAL_FIELDS = %w[id target base_rev file change reason quotes self_test].freeze
      FACT_FIELDS = %w[id exact_text quote].freeze

      module_function

      def run(report, digest = nil)
        refuse('the report is not a JSON object') unless report.is_a?(Hash)
        skipped = report.fetch('skipped', [])
        refuse('invalid skipped items') unless skipped.is_a?(Array) && skipped.all? { |item| item.is_a?(String) }
        Secrets.scan_report!(report)
        lessons = report['lessons']
        proposals = report['proposals']
        facts = report['facts']
        refuse('the report has no lessons list') unless lessons.is_a?(Array)
        refuse('the report has no proposals list') unless proposals.is_a?(Array)
        refuse('the report has no facts list') unless facts.is_a?(Array)

        lessons.each_with_index do |lesson, index|
          refuse("lesson #{index + 1} is not text") unless text?(lesson)
        end

        digest_text = nil
        unless digest.nil?
          refuse('the digest has no text') unless digest.is_a?(Hash) && digest['text'].is_a?(String)
          digest_text = digest['text']
        end

        seen = {}
        proposals.each_with_index do |proposal, index|
          where = "proposal #{index + 1}"
          refuse("#{where} is not an object") unless proposal.is_a?(Hash)
          refuse("#{where} has an unknown field") unless (proposal.keys - PROPOSAL_FIELDS).empty?
          id = proposal['id']
          refuse("#{where} has an unsafe id") unless safe_id?(id)
          refuse("#{where} uses the same id as another proposal") if seen[id]
          seen[id] = true
          refuse("#{where} has no safe target name") unless safe_target?(proposal['target'])
          refuse("#{where} has an invalid base_rev") unless valid_base_rev?(proposal['base_rev'])
          refuse("#{where} has an unsafe file path") unless safe_file?(proposal['file'])
          refuse("#{where} has no replacement text") unless text?(proposal['change'])
          refuse("#{where} has no reason") unless text?(proposal['reason'])
          refuse("#{where} has no self_test") unless text?(proposal['self_test'])
          quotes = proposal['quotes']
          refuse("#{where} has no quotes list") unless quotes.is_a?(Array) && !quotes.empty?
          quotes.each do |quote|
            refuse("#{where} has an empty quote") unless text?(quote)
            if digest_text && !digest_text.include?(quote)
              refuse("#{where} has a quote that is not in the digest")
            end
          end
        end

        seen = {}
        facts.each_with_index do |fact, index|
          where = "fact #{index + 1}"
          refuse("#{where} is not an object") unless fact.is_a?(Hash)
          refuse("#{where} has an unknown field") unless (fact.keys - FACT_FIELDS).empty?
          id = fact['id']
          refuse("#{where} has an unsafe id") unless safe_id?(id)
          refuse("#{where} uses the same id as another fact") if seen[id]
          seen[id] = true
          refuse("#{where} has no exact_text") unless text?(fact['exact_text'])
          quote = fact['quote']
          refuse("#{where} has no quote") unless text?(quote)
          if digest_text && !digest_text.include?(quote)
            refuse("#{where} has a quote that is not in the digest")
          end
        end
        report
      end

      def refuse(detail)
        raise Dream::Error.new(2, detail)
      end

      def text?(value)
        value.is_a?(String) && value.valid_encoding? && !value.strip.empty? && !value.include?("\0")
      end

      def safe_id?(id)
        id.is_a?(String) && id.valid_encoding? &&
          id.match?(/\A[A-Za-z0-9][A-Za-z0-9._-]{0,79}\z/)
      end

      def safe_file?(path)
        return false unless path.is_a?(String) && path.valid_encoding?
        return false if path.empty? || path.bytesize > 1024
        return false if path.start_with?('/') || path.include?('\\')
        return false if path.include?("\0") || path.match?(/[[:cntrl:]]/)
        parts = path.split('/', -1)
        return false if parts.empty?
        parts.none? do |part|
          part.empty? || part == '.' || part == '..' || part.downcase == '.git'
        end
      end

      def safe_target?(target)
        target.is_a?(String) && target.valid_encoding? && !target.strip.empty? &&
          target.bytesize <= 200 && !target.match?(/[[:cntrl:]]/)
      end

      def valid_base_rev?(rev)
        rev.is_a?(String) && rev.match?(BASE_REV)
      end
    end
  end
end
