module Dream
  module Signals
    module Logs
      LEVELS = %w[info warning error].freeze
      DEFAULT_DAYS = 30
      POLL = 0.2

      module_function

      def path(c)
        File.join(c['data_dir'], 'log.jsonl')
      end

      def record(c, run, level, block, text)
        unless LEVELS.include?(level)
          raise Dream::Error.new(70, 'log level must be info, warning or error')
        end

        entry = {
          'format' => 1,
          'time' => Dream.now,
          'level' => level,
          'run' => Text.clean(run, 120),
          'block' => Text.clean(block, 120),
          'text' => Text.clean(text)
        }
        file = path(c)
        FileUtils.mkdir_p(File.dirname(file), mode: 0700)
        File.open(file, File::RDWR | File::APPEND | File::CREAT, 0600) do |io|
          io.flock(File::LOCK_EX)
          prune(io, c)
          io.write(JSON.generate(entry) + "\n")
          io.flush
        end
        entry
      end

      def log(c, last, run, follow, json)
        limit = parse_last(last)
        file = path(c)
        offset = initial(file, limit, run, json)
        follow_file(file, offset, run, json) if follow
        ''
      end

      def parse_last(value)
        return nil if value.nil? || value.to_s.empty?

        text = value.to_s
        raise Dream::Error.new(64, 'last must be a positive number') unless text.match?(/\A[0-9]+\z/)

        number = text.to_i
        raise Dream::Error.new(64, 'last must be a positive number') if number < 1

        number
      end

      def initial(file, limit, run, json)
        return 0 unless File.file?(file)

        data = File.open(file, 'rb') { |io| io.read }
        rows = []
        data.each_line do |line|
          item = entry(line, run)
          rows << item if item
        end
        rows = rows.last(limit) if limit
        rows.each { |item| emit(item, json) }
        $stdout.flush
        data.bytesize
      rescue Errno::ENOENT
        0
      end

      def follow_file(file, offset, run, json)
        offset = 0 unless offset.is_a?(Integer)
        buffer = String.new
        buffer.force_encoding(Encoding::BINARY)
        loop do
          begin
            if File.file?(file)
              size = File.size(file)
              if size < offset
                offset = 0
                buffer = String.new
                buffer.force_encoding(Encoding::BINARY)
              end
              if size > offset
                chunk = File.open(file, 'rb') do |io|
                  io.seek(offset)
                  io.read(size - offset)
                end
                offset += chunk.bytesize
                buffer << chunk
                while (index = buffer.index("\n"))
                  line = buffer.slice!(0, index + 1)
                  item = entry(line, run)
                  emit(item, json) if item
                end
                $stdout.flush
              end
            end
          rescue Errno::ENOENT
            nil
          end
          sleep POLL
        end
      rescue Errno::EPIPE
        nil
      end

      def entry(line, run)
        item = normalize(parse(line))
        return nil unless item
        return nil if !run.nil? && !run.to_s.empty? && item['run'] != run.to_s

        item
      end

      def emit(item, json)
        if json
          $stdout.write(JSON.generate(item) + "\n")
        else
          parts = [item['time'], item['level'], "run=#{item['run']}", "block=#{item['block']}"]
          parts << item['text'] unless item['text'].empty?
          $stdout.write(parts.join(' ') + "\n")
        end
      end

      def prune(io, c)
        cutoff = Time.now.utc - days(c) * 86400
        io.rewind
        first = io.gets
        return unless first
        return unless stale?(first, cutoff)

        io.rewind
        kept = []
        io.each_line do |line|
          item = normalize(parse(line))
          next unless item

          stamp = parse_time(item['time'])
          next unless stamp && stamp >= cutoff

          kept << JSON.generate(item) + "\n"
        end
        io.rewind
        io.truncate(0)
        io.write(kept.join)
        io.flush
      end

      def stale?(line, cutoff)
        item = parse(line)
        return true unless item

        stamp = parse_time(item['time'])
        stamp.nil? || stamp < cutoff
      end

      def days(c)
        value = c['log_days']
        value.is_a?(Integer) && value.positive? ? value : DEFAULT_DAYS
      end

      def parse(line)
        text = line.to_s.dup.force_encoding(Encoding::UTF_8)
        text = text.scrub('?') unless text.valid_encoding?
        data = JSON.parse(text)
        data.is_a?(Hash) ? data : nil
      rescue JSON::ParserError
        nil
      end

      def normalize(data)
        return nil unless data.is_a?(Hash)

        level = data['level'].to_s
        level = 'info' unless LEVELS.include?(level)
        {
          'format' => 1,
          'time' => Text.clean(data['time'], 80),
          'level' => level,
          'run' => Text.clean(data['run'], 120),
          'block' => Text.clean(data['block'], 120),
          'text' => Text.clean(data['text'])
        }
      end

      def parse_time(value)
        return nil if value.nil? || value.to_s.empty?

        Time.iso8601(value.to_s).utc
      rescue ArgumentError
        nil
      end
    end
  end
end
