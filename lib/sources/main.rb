require_relative 'common'
require_relative 'folder'
require_relative 'command'
require_relative 'digest'

module Dream
  module Sources
    module_function

    def sessions(c, from, to, skipped = nil)
      from_time = parse_time(from)
      to_time = parse_time(to)
      raise Dream::Error.new(78, 'sessions from must be an ISO8601 UTC time') if from_time.nil?
      raise Dream::Error.new(78, 'sessions to must be an ISO8601 UTC time') if to_time.nil?
      raise Dream::Error.new(78, 'sessions from must be before to') if from_time >= to_time

      rows = if c['sessions_cmd']
               command_sessions(c, from, to, from_time, to_time, skipped)
             else
               folder_sessions(c, from_time, to_time, skipped)
             end
      rows.each_with_index.sort_by { |row, index| [parse_time(row['time']), index] }.map(&:first)
    end
  end
end
