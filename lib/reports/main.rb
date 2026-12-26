module Dream
  module Reports
    module_function

    def state(c, name)
      File.join(c['data_dir'], 'state', name)
    end

    def date!(date)
      raise ArgumentError unless date.is_a?(String) && date.match?(/\A\d{4}-\d{2}-\d{2}(?:-\d{12})?\z/)
      raise ArgumentError unless Date.iso8601(date[0, 10]).to_s == date[0, 10]
      date
    rescue ArgumentError
      raise Error.new(78, 'report date must be YYYY-MM-DD')
    end

    def markdown(report, hash)
      lines = ["# Dream #{report['date']}", "Report SHA-256: #{hash}", '## Lessons']
      report['lessons'].each { |lesson| lines << lesson }
      lines << '## Proposals'
      report['proposals'].each do |p|
        lines << "### #{p['id']}: #{p['target']} / #{p['file']}" << "Base: #{p['base_rev']}"
        lines << "Reason: #{p['reason']}" << "Self-test: #{p['self_test']}"
        p['quotes'].each { |quote| lines << "Quote: #{quote}" }
        lines << 'Replacement:' << p['change'].lines.map { |line| "    #{line}" }.join
        lines << "Decision for #{p['id']}: accept or reject"
      end
      lines << '## Facts'
      report['facts'].each { |f| lines << "#{f['id']}: #{f['exact_text']}" << "Quote: #{f['quote']}" }
      lines << '## Skipped' unless report['skipped'].empty?
      lines.concat(report['skipped']).join("\n\n") + "\n"
    end

    def publish(c, report, date, nightly: false)
      date!(date)
      report = report.select { |k, _| SPEC['report'].include?(k) }
      report.merge!('date' => date, 'format' => 1)
      report['skipped'] ||= []
      Review.check(report)
      Dream.lock(state(c, 'publish.lock')) do
        if nightly && File.exist?(File.join(c['report_dir'], date + '.json'))
          date += Time.now.utc.strftime('-%H%M%S%6N')
          report['date'] = date
        end
        bytes = JSON.pretty_generate(report) + "\n"
        hash = Digest::SHA256.hexdigest(bytes)
        base = File.join(c['report_dir'], date)
        if File.exist?(base + '.json') && File.binread(base + '.json') != bytes.b
          raise Error.new(2, 'a different report already exists for this date')
        end
        Dream.atomic(base + '.md', markdown(report, hash))
        Dream.atomic(base + '.json', bytes)
        {'format' => 1, 'date' => date, 'report_hash' => hash, 'report' => base + '.md'}
      end
    end

    def dates(c)
      Dir.children(c['report_dir']).grep(/\A\d{4}-\d{2}-\d{2}(?:-\d{12})?\.json\z/).sort_by { |s| s.delete_suffix('.json') }.reverse
    rescue Errno::ENOENT
      []
    end

    def read(c, selector = 'newest', optional: false)
      by_hash = selector.match?(/\A[a-f0-9]{64}\z/)
      files = by_hash || selector == 'newest' ? dates(c) : [date!(selector) + '.json']
      return if optional && files.empty?
      files.each do |name|
        path = File.join(c['report_dir'], name)
        bytes = File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
          raise Error.new(2, 'report is not a regular file') unless file.stat.file?
          file.read
        end
        hash = Digest::SHA256.hexdigest(bytes)
        next if by_hash && hash != selector
        report = JSON.parse(bytes)
        unless report.is_a?(Hash) && report['format'] == 1 && report['date'] == name.delete_suffix('.json')
          raise Error.new(2, 'invalid report header')
        end
        Review.check(report)
        return report, hash
      end
      raise Error.new(by_hash ? 2 : 78, 'no matching report')
    rescue JSON::ParserError, SystemCallError
      raise Error.new(by_hash ? 2 : 78, 'cannot read the requested report')
    end

    def facts(c, report, hash)
      path = state(c, "#{hash}.json")
      saved = File.exist?(path) ? JSON.parse(File.read(path)) : {}
      unless saved.is_a?(Hash) && saved.values.all? { |row| row.is_a?(Hash) && SPEC['fact_states'].include?(row['memory_state']) && (row.keys - %w[memory_state memory_ref]).empty? }
        raise Error.new(1, 'invalid fact journal')
      end
      report['facts'].map do |fact|
        fact.merge(saved.fetch(fact['id'], {'memory_state' => 'open'}))
      end
    end

    def update(c, report, hash, changes)
      Dream.lock(state(c, 'facts.lock')) do
        items = facts(c, report, hash).to_h { |fact| [fact['id'], fact] }
        seen = {}
        unless changes.is_a?(Array) && changes.all? { |row| row.is_a?(Hash) }
          raise Error.new(78, 'expected a list of fact updates')
        end
        changes.each do |row|
          id, new_state, ref = row.values_at('id', 'state', 'memory_ref')
          unless items.key?(id) && !seen[id] && SPEC['fact_states'].include?(new_state) &&
                 (row.keys - %w[id state memory_ref]).empty? && (ref.nil? || ref.is_a?(String) || ref.is_a?(Integer))
            raise Error.new(78, 'invalid fact update')
          end
          seen[id] = true
          items[id]['memory_state'] = new_state
          items[id]['memory_ref'] = ref if ref
        end
        journal = items.transform_values { |item| item.slice('memory_state', 'memory_ref') }
        Dream.atomic(state(c, "#{hash}.json"), JSON.generate(journal))
      end
    end
  end
end
