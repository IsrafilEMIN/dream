require 'json'
require 'time'

module Dream
  module Sources
    module_function

    def utf8(text)
      if text.encoding == Encoding::UTF_8
        text.valid_encoding? ? text : text.scrub
      else
        begin
          text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        rescue EncodingError
          text.dup.force_encoding(Encoding::UTF_8).scrub
        end
      end
    end

    def parse_time(value)
      return nil unless value.is_a?(String)
      string = value.strip
      return nil if string.empty?
      begin
        Time.iso8601(string).utc
      rescue ArgumentError, TypeError
        nil
      end
    end

    def normalize_row(raw)
      return [nil, 'not an object'] unless raw.is_a?(Hash)

      id = raw['id']
      id = id.to_s if id.is_a?(Integer)
      return [nil, 'missing id'] unless id.is_a?(String) && !id.strip.empty?
      id = id.strip
      return [nil, 'invalid id'] if id.include?("\n") || id.include?("\r")

      raw_time = raw['time']
      return [nil, 'missing time'] if raw_time.nil?
      return [nil, 'invalid time'] unless raw_time.is_a?(String) && parse_time(raw_time)
      time = raw_time.strip

      raw_role = raw['role']
      return [nil, 'missing role'] unless raw_role.is_a?(String) && !raw_role.strip.empty?
      role = raw_role.strip
      return [nil, 'invalid role'] if role.include?("\n") || role.include?("\r")

      raw_text = raw['text']
      return [nil, 'missing text'] if raw_text.nil?
      return [nil, 'text is not a string'] unless raw_text.is_a?(String)

      [{'id' => id, 'time' => time, 'role' => role, 'text' => utf8(raw_text)}, nil]
    end

    def in_window?(row, from_time, to_time)
      time = parse_time(row['time'])
      !time.nil? && time >= from_time && time < to_time
    end

    def append_skip(skipped, text)
      skipped << text if skipped.is_a?(Array)
    end

    def cut_bytes(text, max_bytes)
      return '' if max_bytes <= 0
      return text if text.bytesize <= max_bytes
      out = text.byteslice(0, max_bytes)
      out = out.force_encoding(Encoding::UTF_8)
      out.valid_encoding? ? out : out.scrub('')
    end

    def cut_with_marker(text, max_bytes)
      return [text, false] if text.bytesize <= max_bytes
      return ['', true] if max_bytes <= 0
      marker = ' [cut]'
      if max_bytes > marker.bytesize + 8
        [cut_bytes(text, max_bytes - marker.bytesize) + marker, true]
      else
        [cut_bytes(text, max_bytes), true]
      end
    end
  end
end
