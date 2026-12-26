module Dream
  module Night
    module_function

    def window(c)
      stop = Time.now.utc
      start = stop - c['window_max_days'] * 86400
      path = Reports.state(c, 'through')
      start = [start, Time.iso8601(File.read(path))].max if File.exist?(path)
      [start.iso8601(6), stop.iso8601(6)]
    end

    def read_record(errors, name)
      yield
    rescue Error, JSON::ParserError, SystemCallError => error
      raise if error.is_a?(Error) && error.code == 77
      errors << name
      nil
    end

    def status(c)
      errors = []
      report, hash = read_record(errors, 'report') { Reports.read(c, optional: true) }
      if report
        states = read_record(errors, 'decisions') { Owner.states(c, hash) }
        facts = read_record(errors, 'facts') { Reports.facts(c, report, hash) }
      end
      failure = read_record(errors, 'failure') do
        path = Reports.state(c, 'failure.json')
        next unless File.exist?(path)
        row = JSON.parse(File.read(path))
        unless row.is_a?(Hash) && row['code'].is_a?(Integer) && row['time'].is_a?(String) && row['text'].is_a?(String)
          raise Error.new(1, 'invalid failure record')
        end
        row
      end
      result = Signals.status(c, report, hash, states || {}, facts || [], failure)
      errors.each do |name|
        result['state'] = 'attention'
        result['messages'] << {'id' => "unreadable:#{name}", 'text' => "cannot read the #{name} record",
                               'do' => 'check local files and permissions', 'since' => Dream.now}
      end
      result
    end

    def notify(c)
      Signals.alerts(c, status(c)) if c['alert']
    rescue Error, SystemCallError, JSON::ParserError
      record(c, 'alert', 'warning', 'alert', 'could not update alerts')
    end

    def record(c, run, level, block, text)
      Signals.record(c, run, level, block, text)
    rescue Error, SystemCallError
      warn 'dream: log unavailable: could not append; check data_dir access'
    end

    def run(c)
      Dream.lock(Reports.state(c, 'night.lock')) do
        id = SecureRandom.hex(8)
        path = Reports.state(c, 'failure.json')
        block = 'sessions'
        begin
          from, to = window(c)
          date = to[0, 10]
          record(c, id, 'info', block, 'review started')
          skipped = []
          rows = Sources.sessions(c, from, to, skipped)
          block = 'digest'
          digest = Sources.digest(rows, c['digest_max_bytes'])
          digest['skipped'].concat(skipped)
          block = 'propose'
          report = Review.propose(c, digest)
          block = 'check'
          Review.check(report, digest)
          block = 'report'
          report['skipped'] = digest['skipped'] + report.fetch('skipped', [])
          result = Reports.publish(c, report, date, nightly: true)
          Dream.atomic(Reports.state(c, 'through'), to)
          File.unlink(path) if File.exist?(path)
          record(c, id, 'info', block, 'report published')
          result.merge('run' => id, 'from' => from, 'to' => to)
        rescue StandardError => error
          code = error.is_a?(Error) ? error.code : 70
          code = 1 if code == 2
          text = "#{block} failed (#{code})"
          record(c, id, 'error', block, text)
          Dream.atomic(path, JSON.generate('time' => Dream.now, 'text' => text, 'code' => code))
          raise Error.new(code, text) if error.is_a?(Error) && error.code != code
          raise
        ensure
          notify(c)
        end
      end
    end
  end
end
