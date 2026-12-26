require 'json'
require_relative 'common'

module Dream
  module Sources
    module_function

    ISO_PATTERN = '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?(?:Z|[+-][0-9]{2}:?[0-9]{2})'
    ISO_RE = Regexp.new(ISO_PATTERN)
    TURN_HINT = /\A(?:user|human|owner|assistant|tool|tool[-_ ]?result|system|complaint|important|error|assistant[-_ ]?error|tool[-_ ]?error)\b/i

    def folder_sessions(c, from_time, to_time, skipped)
      root = c['sessions_dir']
      unless root.is_a?(String) && !root.empty? && File.directory?(root)
        raise Dream::Error.new(78, 'sessions_dir is missing or not a readable folder')
      end
      rows = []
      walk_folder(root, '', skipped, true) do |path, relative|
        extension = File.extname(path).downcase
        next unless ['.jsonl', '.md', '.markdown'].include?(extension)
        begin
          content = utf8(File.binread(path).force_encoding(Encoding::UTF_8))
          mtime = File.mtime(path).utc
        rescue SystemCallError => error
          append_skip(skipped, "#{relative}: cannot read (#{error.class})")
          next
        end
        if extension == '.jsonl'
          rows.concat(read_jsonl_file(content, relative, from_time, to_time, skipped))
        else
          rows.concat(read_markdown_file(content, relative, mtime, from_time, to_time, skipped))
        end
      end
      rows
    end

    def walk_folder(dir, prefix, skipped, required, &block)
      names = begin
        Dir.children(dir).sort
      rescue SystemCallError => error
        if required
          raise Dream::Error.new(78, "sessions_dir is not readable (#{error.class})")
        end
        append_skip(skipped, "#{prefix}: cannot list (#{error.class})")
        return
      end
      names.each do |name|
        path = File.join(dir, name)
        relative = prefix.empty? ? name : "#{prefix}/#{name}"
        stat = begin
          File.lstat(path)
        rescue SystemCallError
          append_skip(skipped, "#{relative}: cannot stat")
          next
        end
        next if stat.symlink?
        if stat.directory?
          next if name == '.git'
          walk_folder(path, relative, skipped, false, &block)
        elsif stat.file?
          yield path, relative
        end
      end
    end

    def read_jsonl_file(content, relative, from_time, to_time, skipped)
      rows = []
      content.each_line.with_index(1) do |raw, line_number|
        line = raw.strip
        next if line.empty?
        begin
          object = JSON.parse(line)
        rescue JSON::ParserError
          append_skip(skipped, "#{relative}:#{line_number}: invalid JSON")
          next
        end
        row, reason = normalize_row(object)
        if row.nil?
          append_skip(skipped, "#{relative}:#{line_number}: #{reason}")
        elsif in_window?(row, from_time, to_time)
          rows << row
        end
      end
      rows
    end

    def parse_turn_heading(line)
      match = line.match(/\A(\#{2,3})[ \t]+(.*?)[ \t]*\z/)
      return nil unless match
      rest = match[2]
      if (found = rest.match(/\A(#{ISO_PATTERN})[ \t]+(.+?)\z/o))
        time = found[1]
        role = found[2].strip
      elsif (found = rest.match(/\A(.+?)[ \t]+(#{ISO_PATTERN})\z/o))
        role = found[1].strip
        time = found[2]
      else
        return [:invalid, rest]
      end
      return [:invalid, rest] if role.empty? || role.include?("\n") || role.include?("\r")
      return [:invalid, rest] unless parse_time(time)
      [:turn, time, role]
    end

    def session_heading(line)
      match = line.match(/\A\#{1,2}[ \t]+Session(?:[ \t]+|:[ \t]*)(.+?)[ \t]*\z/i)
      return [true, match[1].strip] if match
      [false, nil]
    end

    def markdown_plain_row(relative, id, content, mtime, from_time, to_time, skipped)
      text = content.sub(/\A\n+/, '').sub(/\n+\z/, '')
      raw = {'id' => id, 'time' => mtime.iso8601(6), 'role' => 'user', 'text' => text}
      row, reason = normalize_row(raw)
      if row.nil?
        append_skip(skipped, "#{relative}: #{reason}")
        []
      elsif in_window?(row, from_time, to_time)
        [row]
      else
        []
      end
    end

    def read_markdown_file(content, relative, mtime, from_time, to_time, skipped)
      default_id = relative.sub(/\.(?:md|markdown)\z/i, '')
      current_id = default_id
      rows = []
      current = nil
      buffer = []
      broken = false
      saw_session_heading = false
      saw_turn = false
      saw_turn_attempt = false

      flush = lambda do
        if current
          text = buffer.join("\n").sub(/\A\n+/, '').sub(/\n+\z/, '')
          unless text.strip.empty?
            raw = {'id' => current[:id], 'time' => current[:time], 'role' => current[:role], 'text' => text}
            row, reason = normalize_row(raw)
            if row.nil?
              append_skip(skipped, "#{relative}:#{current[:line]}: #{reason}")
            elsif in_window?(row, from_time, to_time)
              rows << row
            end
          end
        end
        current = nil
        buffer = []
      end

      content.each_line.with_index(1) do |raw, line_number|
        line = raw.chomp
        is_session, id = session_heading(line)
        if is_session
          flush.call
          broken = false
          saw_session_heading = true
          current_id = id && !id.empty? ? id : default_id
          next
        end

        heading = parse_turn_heading(line)
        if heading.nil?
          buffer << line if current && !broken
          next
        end

        if heading[0] == :turn
          saw_turn_attempt = true
          flush.call
          broken = false
          saw_turn = true
          current = {id: current_id, time: heading[1], role: heading[2], line: line_number}
          buffer = []
        else
          rest = heading[1]
          dated = rest.match?(ISO_RE) || rest.match?(/[0-9]{4}-[0-9]{2}-[0-9]{2}/)
          if dated || (saw_turn && rest.match?(TURN_HINT))
            saw_turn_attempt = true
            flush.call
            broken = true
            append_skip(skipped, "#{relative}:#{line_number}: invalid turn heading")
          elsif current && !broken
            buffer << line
          end
        end
      end
      flush.call

      if !saw_turn && !saw_turn_attempt && !content.strip.empty?
        id = saw_session_heading && !current_id.empty? ? current_id : default_id
        rows.concat(markdown_plain_row(relative, id, content, mtime, from_time, to_time, skipped))
      end
      rows
    end
  end
end
