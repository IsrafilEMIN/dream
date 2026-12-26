require_relative 'common'

module Dream
  module Sources
    module_function

    def digest(rows, limit)
      raise Dream::Error.new(1, 'sessions must be a list') unless rows.is_a?(Array)
      raise Dream::Error.new(78, 'invalid digest limit') unless limit.is_a?(Integer) && limit >= 0
      groups = {}
      skipped = []
      rows.each_with_index do |raw, index|
        row, reason = normalize_row(raw)
        if row
          (groups[row['id']] ||= []) << row
        else
          skipped << "row #{index + 1}: #{reason}"
        end
      end
      footer = skipped.empty? ? '' : "[skipped #{skipped.size} broken entries: #{skipped.first(3).join('; ')}]"
      sessions = groups.map { |id, turns| prepare_session(id, turns) }
      room = [limit - footer.bytesize - 2 * sessions.size, 0].max
      budgets = shares(sessions.map { |s| s[:size] }, room)
      sections = []
      sessions.each_with_index do |session, i|
        text = render_session(session, budgets[i], skipped)
        sections << text unless text.empty?
      end
      sections << footer unless footer.empty?
      {'format' => 1, 'text' => cut_bytes(sections.join("\n\n"), limit), 'skipped' => skipped}
    end

    def shares(sizes, remaining)
      result = Array.new(sizes.length)
      sizes.each_index.sort_by { |i| sizes[i] }.each_with_index do |index, used|
        result[index] = [sizes[index], remaining / (sizes.length - used)].min
        remaining -= result[index]
      end
      result
    end

    def prepare_session(id, turns)
      header = "## Session #{id}"
      turns = turns.each_with_index.sort_by { |row, i| [parse_time(row['time']), i] }.map(&:first)
      last = turns.rindex { |row| row['role'].match?(/\Aassistant\z/i) }
      entries = turns.each_with_index.map do |row, i|
        role = row['role']
        tier = case role
               when /\A(user|human|owner)\z|complaint|important/i then 0
               when /error/i then 1
               else i == last ? 2 : 3
               end
        head = "\n\n### #{role} #{row['time']}\n"
        body = row['text'].sub(/\n+\z/, '')
        {head: head, body: body, tier: tier, size: head.bytesize + body.bytesize}
      end
      {id: id, header: header, entries: entries, size: header.bytesize + entries.sum { |e| e[:size] }}
    end

    def render_session(session, budget, skipped)
      id, header, entries, size = session.values_at(:id, :header, :entries, :size)
      if size <= budget
        return entries.each_with_object(header) { |entry, text| text << entry[:head] << entry[:body] }
      end
      available = budget - header.bytesize
      room = available - [available / 3, 110].min
      pieces = Array.new(entries.size)
      important_cut = false
      cuts = 0
      entries.each_index.group_by { |i| entries[i][:tier] }.sort.each do |tier, indices|
        limits = shares(indices.map { |i| entries[i][:size] }, [room, 0].max)
        keep_whole = tier == 3 && pieces.any?
        indices.each_with_index do |index, j|
          head, body, bytes = entries[index].values_at(:head, :body, :size)
          allowance = limits[j]
          important_cut = true if tier < 3 && allowance < bytes
          next if allowance <= head.bytesize && allowance < bytes
          next if keep_whole && allowance < bytes
          excerpt, cut = cut_with_marker(body, allowance - head.bytesize)
          pieces[index] = head + excerpt
          cuts += 1 if cut
          room -= pieces[index].bytesize
        end
      end
      omitted = pieces.count(nil)
      if omitted == entries.size
        skipped << "session #{id}: left out by the limit (#{size} bytes)"
        return ''
      end
      text = header + pieces.join
      detail = "#{cuts} entries cut, #{omitted} entries left out"
      note = important_cut ? 'important turns cut' : 'important turns are present'
      skipped << "session #{id}: shortened to #{text.bytesize} of #{size} bytes (#{detail}; #{note})"
      text << cut_bytes("\n\n[shortened: #{note}; #{detail}]", budget - text.bytesize)
    end
  end
end
