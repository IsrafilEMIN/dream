require 'json'
require_relative 'common'

module Dream
  module Sources
    module_function

    def command_sessions(c, from, to, from_time, to_time, skipped)
      command = c['sessions_cmd']
      raise Dream::Error.new(78, 'sessions_cmd is not configured') unless command.is_a?(Array) && !command.empty?
      root = c['sessions_dir']
      argv = command.dup
      argv << root if root.is_a?(String) && !root.empty?
      argv << '--from' << from << '--to' << to
      output = Dream.command(argv, '', c['timeout'])
      parse_command_output(output, from_time, to_time, skipped)
    end

    def parse_command_output(output, from_time, to_time, skipped)
      rows = []
      utf8(output).each_line.with_index(1) do |raw, line_number|
        line = raw.strip
        next if line.empty?
        begin
          object = JSON.parse(line)
        rescue JSON::ParserError
          append_skip(skipped, "sessions_cmd line #{line_number}: invalid JSON")
          next
        end
        row, reason = normalize_row(object)
        if row.nil?
          append_skip(skipped, "sessions_cmd line #{line_number}: #{reason}")
        elsif in_window?(row, from_time, to_time)
          rows << row
        end
      end
      rows
    end
  end
end
