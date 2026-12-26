require_relative 'dream'

module Dream
  class CLI
    def initialize(args)
      @args = args.dup
      @opts = {}
      @json = args.include?('--json')
    end

    def options
      until @args.empty?
        token = @args.shift
        unless token.start_with?('--')
          @words << token
          next
        end
        key = token.delete_prefix('--')
        raise Error.new(64, "duplicate --#{key}") if @opts.key?(key)
        if %w[json follow].include?(key)
          @opts[key] = true
        else
          value = @args.shift
          raise Error.new(key == 'config' ? 78 : 64, "--#{key} needs a value") if !value || value.start_with?('--')
          @opts[key] = value
        end
      end
      @cmd = @words.shift || 'help'
      allowed = SPEC['commands'][@cmd]
      raise Error.new(64, 'unknown command') unless allowed
      extra = @opts.keys - allowed - %w[config json]
      raise Error.new(64, "unexpected --#{extra.first}") unless extra.empty?
      %w[limit last].each do |key|
        next unless @opts[key]
        raise Error.new(64, "invalid --#{key}") unless @opts[key].match?(/\A[1-9]\d*\z/)
        @opts[key] = @opts[key].to_i
      end
    end

    def call
      @words = []
      options
      return help if @cmd == 'help'
      path = @opts['config']
      raise Error.new(78, 'missing --config <path>') unless path && File.file?(path)
      Owner.config!(File.expand_path(path)) if %w[decide apply].include?(@cmd)
      @c = Settings.load(path)
      check_args
      result = dispatch
      puts(@json ? JSON.generate(result) : plain(result)) if result
      @cmd == 'status' && result['state'] == 'attention' ? 1 : 0
    rescue Error => error
      failure(error.code, error.message)
    rescue Interrupt
      failure(130, 'keyboard interrupt')
    rescue SignalException => signal
      failure(128 + signal.signo, 'process signal')
    rescue SystemCallError => error
      failure(1, "file operation failed (#{error.class})")
    rescue StandardError => error
      failure(70, "#{@cmd} (#{error.class})")
    end

    def failure(code, detail)
      name, reason, action = EXITS.fetch(code, EXITS[70])
      text = "dream: #{reason}: #{detail}; #{action}"
      warn(@json ? JSON.generate(format: 1, code: code, error: name, text: text) : text)
      code
    end

    def help
      case @words
      when ['exits']
        puts(@json ? JSON.generate(format: 1, exits: EXITS) : File.read(File.join(__dir__, '../spec/exit-codes')))
      when []
        puts(@json ? JSON.generate(format: 1, commands: SPEC['commands']) : "dream COMMAND --config FILE [--json]\n#{SPEC['commands'].keys.join(' ')}\nSee dream help exits for exit codes.")
      else
        raise Error.new(64, 'expected help exits')
      end
      0
    end

    def check_args
      count = case @cmd
              when 'decide', 'apply' then 1
              when 'facts' then @words.first == 'done' ? 2 : (0..1)
              when 'proposals' then 0..1
              else 0
              end
      raise Error.new(64, "wrong arguments for #{@cmd}") unless count === @words.size
      %w[sessions_dir model_cmd].each do |key|
        required = key == 'sessions_dir' ? %w[sessions run] : %w[ask propose run]
        next if key == 'sessions_dir' && @c['sessions_cmd']
        raise Error.new(78, "missing #{key}") if required.include?(@cmd) && !@c[key]
      end
    end

    def input
      JSON.parse(STDIN.read)
    rescue JSON::ParserError
      raise Error.new(@cmd == 'facts' ? 78 : 1, 'expected JSON on stdin')
    end

    def dispatch
      c = @c
      case @cmd
      when 'run' then Night.run(c)
      when 'status' then Night.status(c)
      when 'log'
        Signals.log(c, @opts['last'], @opts['run'], @opts['follow'], @json)
        nil
      when 'sessions'
        from, to = Night.window(c)
        skipped = []
        rows = Sources.sessions(c, @opts.fetch('from', from), @opts.fetch('to', to), skipped)
        skipped.each { |item| warn "dream: session skipped: #{item}; check source input" }
        rows.each { |row| puts JSON.generate(row) }
        nil
      when 'digest'
        begin
          rows = STDIN.each_line.map { |line| JSON.parse(line) }
        rescue JSON::ParserError
          raise Error.new(1, 'expected session JSONL')
        end
        Sources.digest(rows, @opts.fetch('limit', c['digest_max_bytes']))
      when 'ask'
        {'format' => 1, 'answer' => Dream.command(c['model_cmd'], STDIN.read, c['timeout'])}
      when 'propose'
        digest = input
        unless digest.is_a?(Hash) && digest['text'].is_a?(String) && digest.fetch('skipped', []).is_a?(Array)
          raise Error.new(1, 'expected digest text and optional skipped list')
        end
        report = Review.propose(c, digest)
        report.merge('format' => 1, 'skipped' => digest.fetch('skipped', []) + report.fetch('skipped', []))
      when 'check', 'report'
        report = input
        Review.check(report)
        return report.slice(*SPEC['report']).merge('format' => 1) if @cmd == 'check'
        result = Reports.publish(c, report, @opts['date'] || report['date'] || Dream.now[0, 10])
        Night.notify(c)
        result
      when 'facts', 'proposals' then list
      when 'decide', 'apply' then owner
      end
    end

    def list
      update = @words.first == 'done'
      selector = @words.last || 'newest'
      Reports.date!(selector) if update
      report, hash = Reports.read(@c, selector)
      if @cmd == 'facts'
        Reports.update(@c, report, hash, input) if update
        Night.notify(@c) if update
        rows = Reports.facts(@c, report, hash)
      else
        states = Owner.states(@c, hash)
        rows = report['proposals'].map { |p| p.merge('state' => states.fetch(p['id'], 'open')) }
      end
      rows.map { |row| row.merge('report_hash' => hash, 'date' => report['date']) }
    end

    def owner
      hash = @words.first
      raise Error.new(2, 'expected full SHA-256') unless hash.match?(/\A[a-f0-9]{64}\z/)
      report, = Reports.read(@c, hash)
      states = if @cmd == 'apply'
                 Owner.apply(@c, hash, report)
               else
                 Owner.decide(@c, hash, report, *%w[accept reject].map { |k| @opts.fetch(k, '').split(',') })
               end
      {'format' => 1, 'report_hash' => hash, 'states' => states}
    ensure
      Night.notify(@c) if report
    end

    def plain(result)
      case @cmd
      when 'status'
        [result['state'], *result['facts'].map { |f| "#{f['name']}: #{f['text']}" },
         *result['messages'].map { |m| "#{m['text']}; #{m['do']}" }].join("\n")
      when 'run', 'report' then "#{result['report']}\nSHA-256: #{result['report_hash']}"
      when 'ask' then result['answer']
      when 'digest' then [result['text'], *result['skipped'].map { |s| "Skipped: #{s}" }].join("\n")
      else JSON.pretty_generate(result)
      end
    end
  end
end
