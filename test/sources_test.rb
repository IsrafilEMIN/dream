require_relative 'helper'
require 'fileutils'

class SourcesTest < DreamTest
  FROM = '2026-01-02T10:00:00Z'
  TO = '2026-01-02T11:00:00Z'

  def write_session(relative, text)
    path = File.join(@cfg['sessions_dir'], relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    path
  end

  def source_rows(from = FROM, to = TO, skipped = nil)
    Dream::Sources.sessions(@cfg, from, to, skipped)
  end

  def test_folder_reads_markdown_and_jsonl_in_window
    write_session('nested/turns.md', [
      '# Session md-one',
      '',
      '## 2026-01-02T10:00:00Z user',
      'Stop rewriting unrelated files.',
      '',
      '## assistant 2026-01-02T10:00:05Z',
      'Sorry.',
      '',
      '### 2026-01-02T10:00:10Z assistant final answer',
      'Done.',
      '',
      '### 2026-01-02T10:00:12Z tool-error',
      'command failed'
    ].join("\n"))
    write_session('nested/deep/rows.jsonl', [
      '{"id":"json-one","time":"2026-01-02T09:59:59Z","role":"user","text":"before"}',
      '{"id":"json-one","time":"2026-01-02T10:00:00Z","role":"user","text":"edge start"}',
      '{"id":"json-one","time":"2026-01-02T10:30:00.000Z","role":"assistant","text":"inside","extra":"dropped"}',
      '{broken',
      '{"id":"json-one","time":"2026-01-02T10:40:00Z","role":"assistant"}',
      '{"id":"json-one","time":"not-a-time","role":"user","text":"bad time"}',
      '{"id":"json-one","time":"2026-01-02T11:00:00Z","role":"user","text":"edge end"}'
    ].join("\n"))
    write_session('broken.md', "## user 2026-01-02\nignored\n")
    plain = write_session('plain.md', "A plain note with two lines.\nSecond line.\n")
    stamp = Time.utc(2026, 1, 2, 10, 20, 0)
    File.utime(stamp, stamp, plain)
    write_session('nested/legacy.markdown', "## user 2026-01-02T10:15:00Z\nhello legacy\n")
    write_session('two.md', "# Session first\n## user 2026-01-02T10:00:30Z\none\n" \
                            "# Session second\n## user 2026-01-02T10:00:40Z\ntwo\n")
    write_session('ignored.txt', 'not a session')

    skipped = []
    rows = source_rows(FROM, TO, skipped)

    assert rows.all? { |row| row.keys.sort == %w[id role text time] }
    ids = rows.map { |row| row['id'] }
    assert_includes ids, 'md-one'
    assert_includes ids, 'json-one'
    assert_includes ids, 'plain'
    assert_includes ids, 'nested/legacy'
    assert_includes ids, 'first'
    assert_includes ids, 'second'

    json_rows = rows.select { |row| row['id'] == 'json-one' }
    assert_equal ['2026-01-02T10:00:00Z', '2026-01-02T10:30:00.000Z'], json_rows.map { |row| row['time'] }
    assert_equal ['edge start', 'inside'], json_rows.map { |row| row['text'] }
    assert_equal ['id', 'role', 'text', 'time'], json_rows.first.keys.sort

    md_rows = rows.select { |row| row['id'] == 'md-one' }
    assert_equal ['user', 'assistant', 'assistant final answer', 'tool-error'], md_rows.map { |row| row['role'] }
    assert_equal 'Stop rewriting unrelated files.', md_rows.first['text']
    assert_equal 'command failed', md_rows.last['text']

    plain_row = rows.find { |row| row['id'] == 'plain' }
    assert_equal 'user', plain_row['role']
    assert_equal '2026-01-02T10:20:00.000000Z', plain_row['time']
    assert_equal "A plain note with two lines.\nSecond line.", plain_row['text']

    assert_equal %w[first second], rows.select { |row| ['first', 'second'].include?(row['id']) }.map { |row| row['id'] }
    assert_equal 'two', rows.find { |row| row['id'] == 'second' }['text']

    times = rows.map { |row| Time.iso8601(row['time']) }
    assert_equal times.sort, times

    assert skipped.any? { |line| line.include?('rows.jsonl:') && line.include?('invalid JSON') }
    assert skipped.any? { |line| line.include?('rows.jsonl:') && line.include?('missing text') }
    assert skipped.any? { |line| line.include?('rows.jsonl:') && line.include?('invalid time') }
    assert skipped.include?('broken.md:1: invalid turn heading')
    assert rows.none? { |row| row['text'].include?('ignored') }
  end

  def test_markdown_without_turns_keeps_subheadings_as_plain_text
    path = write_session('notes.md', "# Notes\n\n## Details\nkeep this line\n")
    stamp = Time.utc(2026, 1, 2, 10, 10, 0)
    File.utime(stamp, stamp, path)

    rows = source_rows
    assert_equal 1, rows.length
    assert_equal 'notes', rows.first['id']
    assert_equal 'user', rows.first['role']
    assert_includes rows.first['text'], '## Details'
    assert_includes rows.first['text'], 'keep this line'
  end

  def test_markdown_without_turns_keeps_role_word_subheadings
    path = write_session('role-notes.md', "# Notes\n\n## Error handling\nkeep errors\n\n## Owner preferences\nkeep prefs\n")
    stamp = Time.utc(2026, 1, 2, 10, 10, 0)
    File.utime(stamp, stamp, path)

    skipped = []
    rows = source_rows(FROM, TO, skipped)
    assert_equal 1, rows.length
    assert_equal 'role-notes', rows.first['id']
    assert_equal 'user', rows.first['role']
    assert_equal '2026-01-02T10:10:00.000000Z', rows.first['time']
    assert_includes rows.first['text'], '## Error handling'
    assert_includes rows.first['text'], '## Owner preferences'
    assert_equal [], skipped
  end

  def test_markdown_turn_mode_treats_role_heading_without_time_as_broken
    write_session('turnmode.md', [
      '## Session t',
      '### user 2026-01-02T10:00:00Z',
      'hello',
      '## assistant not-a-time',
      'ignored'
    ].join("\n"))

    skipped = []
    rows = source_rows(FROM, TO, skipped)
    assert_equal ['hello'], rows.map { |row| row['text'] }
    assert_equal ['t'], rows.map { |row| row['id'] }
    assert_includes skipped, 'turnmode.md:4: invalid turn heading'
  end

  def test_integer_session_ids_are_converted_to_strings
    write_session('numeric.jsonl', [
      '{"id":42,"time":"2026-01-02T10:00:00Z","role":"user","text":"numeric"}',
      '{"id":0,"time":"2026-01-02T10:01:00Z","role":"assistant","text":"zero"}'
    ].join("\n"))

    rows = source_rows
    assert_equal ['42', '0'], rows.map { |row| row['id'] }
    assert_equal ['numeric', 'zero'], rows.map { |row| row['text'] }

    digest = Dream::Sources.digest([{'id' => 7, 'time' => '2026-01-02T10:00:00Z', 'role' => 'user', 'text' => 'digest'}], 1000)
    assert_includes digest['text'], '## Session 7'
    assert_equal [], digest['skipped']
  end

  def test_folder_skips_symlinks_and_reads_session_heading_level_two
    real = write_session('real.md', "## Session md-two\n### user 2026-01-02T10:00:00Z\nhi\n")
    File.symlink(real, File.join(@cfg['sessions_dir'], 'link.md'))

    rows = source_rows
    assert_equal ['md-two'], rows.map { |row| row['id'] }
    assert_equal ['hi'], rows.map { |row| row['text'] }
  end

  def test_sessions_command_gets_directory_before_flags_and_skips_bad_lines
    script = File.join(@dir, 'source.rb')
    expected_dir = @cfg['sessions_dir']
    File.write(script, <<~RUBY)
      require 'json'
      dir, flag_from, from, flag_to, to = ARGV
      exit 9 unless ARGV.length == 5
      exit 9 unless File.realpath(dir) == File.realpath(#{expected_dir.inspect})
      exit 9 unless flag_from == '--from' && from == #{FROM.inspect}
      exit 9 unless flag_to == '--to' && to == #{TO.inspect}
      puts JSON.generate('id' => 'cmd', 'time' => '2026-01-02T10:05:00Z', 'role' => 'user', 'text' => 'first')
      puts JSON.generate('id' => 'cmd', 'time' => '2026-01-02T09:00:00Z', 'role' => 'user', 'text' => 'before')
      puts '{not json'
      puts JSON.generate('id' => 'cmd', 'time' => '2026-01-02T10:45:00Z', 'role' => 'assistant', 'text' => 'second')
      puts JSON.generate('id' => 'cmd', 'time' => '2026-01-02T11:00:00Z', 'role' => 'user', 'text' => 'at end')
    RUBY
    folder_path = write_session('folder.md', "ignored because command wins\n")
    stamp = Time.utc(2026, 1, 2, 10, 30, 0)
    File.utime(stamp, stamp, folder_path)
    configure('sessions_cmd' => [RbConfig.ruby, script], 'timeout' => 120)

    skipped = []
    rows = source_rows(FROM, TO, skipped)
    assert_equal ['first', 'second'], rows.map { |row| row['text'] }
    assert_equal ['cmd', 'cmd'], rows.map { |row| row['id'] }
    assert skipped.any? { |line| line.include?('sessions_cmd line 3: invalid JSON') }
    assert rows.none? { |row| row['text'].include?('ignored') }
  end

  def test_sessions_command_works_without_directory
    script = File.join(@dir, 'no_dir.rb')
    File.write(script, <<~RUBY)
      require 'json'
      exit 9 unless ARGV == ['--from', #{FROM.inspect}, '--to', #{TO.inspect}]
      puts JSON.generate('id' => 'nodir', 'time' => '2026-01-02T10:05:00Z', 'role' => 'user', 'text' => 'ok')
    RUBY
    configure('sessions_dir' => nil, 'sessions_cmd' => [RbConfig.ruby, script], 'timeout' => 120)
    rows = source_rows
    assert_equal ['ok'], rows.map { |row| row['text'] }
    assert_equal 'nodir', rows.first['id']
  end

  def test_sessions_command_failure_raises
    script = File.join(@dir, 'fail.rb')
    File.write(script, "exit 2\n")
    configure('sessions_cmd' => [RbConfig.ruby, script], 'timeout' => 120)
    error = assert_raises(Dream::Error) { source_rows }
    assert_equal 1, error.code
  end

  def test_sessions_rejects_missing_root_and_bad_range
    error = assert_raises(Dream::Error) { Dream::Sources.sessions({'sessions_dir' => nil}, FROM, TO) }
    assert_equal 78, error.code
    error = assert_raises(Dream::Error) { Dream::Sources.sessions(@cfg, 'not-a-time', TO) }
    assert_equal 78, error.code
    error = assert_raises(Dream::Error) { Dream::Sources.sessions(@cfg, FROM, 'not-a-time') }
    assert_equal 78, error.code
    error = assert_raises(Dream::Error) { source_rows(TO, TO) }
    assert_equal 78, error.code
    error = assert_raises(Dream::Error) { source_rows(TO, FROM) }
    assert_equal 78, error.code

    configure('sessions_dir' => File.join(@dir, 'missing-folder'))
    error = assert_raises(Dream::Error) { source_rows }
    assert_equal 78, error.code

    file_root = File.join(@dir, 'file-root')
    File.write(file_root, 'not a directory')
    configure('sessions_dir' => file_root)
    error = assert_raises(Dream::Error) { source_rows }
    assert_equal 78, error.code
  end

  def test_digest_renders_sessions_and_roundtrips_markdown
    rows = [
      {'id' => 's1', 'time' => '2026-01-02T10:00:00Z', 'role' => 'user', 'text' => 'hello'},
      {'id' => 's1', 'time' => '2026-01-02T10:01:00Z', 'role' => 'assistant', 'text' => 'hi there'}
    ]
    result = Dream::Sources.digest(rows, 10_000)
    assert_equal 1, result['format']
    assert_equal [], result['skipped']
    assert_includes result['text'], '## Session s1'
    assert_includes result['text'], '### user 2026-01-02T10:00:00Z'
    assert_includes result['text'], 'hello'
    assert result['text'].bytesize <= 10_000

    write_session('roundtrip.md', result['text'])
    assert_equal rows, source_rows(FROM, TO)
  end

  def test_digest_skips_broken_rows_and_keeps_good
    rows = [
      {'id' => 'good', 'time' => '2026-01-02T10:00:00Z', 'role' => 'user', 'text' => 'keep me'},
      nil,
      {'id' => '', 'time' => '2026-01-02T10:00:01Z', 'role' => 'user', 'text' => 'bad id'},
      {'id' => 'bad', 'time' => 'not-a-time', 'role' => 'user', 'text' => 'bad time'},
      {'id' => 'bad', 'time' => '2026-01-02T10:00:02Z', 'role' => 'user', 'text' => 123},
      'string row'
    ]
    result = Dream::Sources.digest(rows, 1000)
    assert_equal 1, result['format']
    assert_includes result['text'], 'keep me'
    assert_includes result['text'], '## Session good'
    assert_equal 5, result['skipped'].length
    assert result['skipped'].any? { |line| line.include?('not an object') }
    assert result['skipped'].any? { |line| line.include?('missing id') }
    assert result['skipped'].any? { |line| line.include?('invalid time') }
    assert result['skipped'].any? { |line| line.include?('text is not a string') }
    assert_includes result['text'], '[skipped 5 broken entries:'
  end

  def test_digest_preserves_complaints_errors_and_final_answer
    complaint = 'COMPLAINT: stop rewriting files I did not ask you to touch.'
    failure = 'ERROR: patch failed on line 4.'
    final = 'FINAL: I will only touch the requested file.'
    filler = 'filler ' * 160
    rows = [
      {'id' => 's1', 'time' => '2026-01-02T10:00:00Z', 'role' => 'user', 'text' => complaint},
      {'id' => 's1', 'time' => '2026-01-02T10:01:00Z', 'role' => 'assistant', 'text' => "working #{filler}"},
      {'id' => 's1', 'time' => '2026-01-02T10:02:00Z', 'role' => 'tool', 'text' => "output #{filler}"},
      {'id' => 's1', 'time' => '2026-01-02T10:03:00Z', 'role' => 'tool-error', 'text' => failure},
      {'id' => 's1', 'time' => '2026-01-02T10:04:00Z', 'role' => 'assistant', 'text' => final},
      {'id' => 's1', 'time' => '2026-01-02T10:05:00Z', 'role' => 'tool', 'text' => "late #{filler}"}
    ]
    result = Dream::Sources.digest(rows, 430)
    text = result['text']
    assert text.bytesize <= 430
    assert_includes text, complaint
    assert_includes text, failure
    assert_includes text, final
    assert_includes text, '[shortened:'
    assert_includes text, 'important turns are present'
    refute text.include?('filler filler filler')
    assert result['skipped'].any? { |line| line.include?('session s1: shortened') }
  end

  def test_digest_splits_a_small_limit_fairly_and_keeps_complaint_starts
    rows = [
      {'id' => 'a', 'time' => '2026-01-02T10:00:00Z', 'role' => 'user', 'text' => 'COMPLAINT: alpha ' + ('x' * 300)},
      {'id' => 'a', 'time' => '2026-01-02T10:01:00Z', 'role' => 'assistant', 'text' => 'y' * 300},
      {'id' => 'b', 'time' => '2026-01-02T10:00:00Z', 'role' => 'user', 'text' => 'COMPLAINT: beta ' + ('z' * 300)},
      {'id' => 'b', 'time' => '2026-01-02T10:01:00Z', 'role' => 'assistant', 'text' => 'w' * 300}
    ]
    result = Dream::Sources.digest(rows, 240)
    text = result['text']
    assert text.bytesize <= 240
    assert_includes text, '## Session a'
    assert_includes text, '## Session b'
    assert_includes text, 'COMPLAINT: alpha'
    assert_includes text, 'COMPLAINT: beta'
    assert result['skipped'].any? { |line| line.include?('session a: shortened') }
    assert result['skipped'].any? { |line| line.include?('session b: shortened') }
  end

  def test_digest_marks_left_out_sessions_and_limits_utf8_safely
    rows = [
      {'id' => 'a', 'time' => '2026-01-02T10:00:00Z', 'role' => 'user', 'text' => 'é' * 80},
      {'id' => 'b', 'time' => '2026-01-02T10:01:00Z', 'role' => 'user', 'text' => 'é' * 80},
      {'id' => 'c', 'time' => '2026-01-02T10:02:00Z', 'role' => 'user', 'text' => 'é' * 80}
    ]
    result = Dream::Sources.digest(rows, 60)
    assert result['text'].bytesize <= 60
    assert result['text'].valid_encoding?
    %w[a b c].each do |id|
      assert result['skipped'].any? { |line| line.include?("session #{id}: left out by the limit") }
    end
  end

  def test_digest_empty_and_invalid_inputs
    empty = Dream::Sources.digest([], 100)
    assert_equal({'format' => 1, 'text' => '', 'skipped' => []}, empty)
    error = assert_raises(Dream::Error) { Dream::Sources.digest('not a list', 100) }
    assert_equal 1, error.code
    error = assert_raises(Dream::Error) { Dream::Sources.digest([], 'many') }
    assert_equal 78, error.code
    error = assert_raises(Dream::Error) { Dream::Sources.digest([], -1) }
    assert_equal 78, error.code
    assert_equal({'format' => 1, 'text' => '', 'skipped' => []}, Dream::Sources.digest([], 0))
  end

  def test_digest_preserves_complaint_and_important_roles
    rows = [
      {'id' => 'roles', 'time' => '2026-01-02T10:00:00Z', 'role' => 'complaint', 'text' => 'COMPLAINT ROLE: stop this.'},
      {'id' => 'roles', 'time' => '2026-01-02T10:01:00Z', 'role' => 'important', 'text' => 'IMPORTANT ROLE: remember this.'},
      {'id' => 'roles', 'time' => '2026-01-02T10:02:00Z', 'role' => 'tool', 'text' => 'z' * 2000}
    ]
    result = Dream::Sources.digest(rows, 420)
    assert_includes result['text'], 'COMPLAINT ROLE: stop this.'
    assert_includes result['text'], 'IMPORTANT ROLE: remember this.'
    refute result['text'].include?('z' * 100)
  end

  def test_cli_sessions_and_digest_json
    path = write_session('plain.md', "hello from cli\n")
    stamp = Time.utc(2026, 1, 2, 10, 20, 0)
    File.utime(stamp, stamp, path)
    out = cli('sessions', '--from', FROM, '--to', TO)
    parsed_rows = out.lines.map { |line| JSON.parse(line) }
    assert_equal 1, parsed_rows.length
    assert_equal 'plain', parsed_rows.first['id']
    assert_equal 'hello from cli', parsed_rows.first['text']

    digest_out = cli('digest', '--json', input: out)
    result = JSON.parse(digest_out)
    assert_equal 1, result['format']
    assert_includes result['text'], 'hello from cli'
    assert_equal [], result['skipped']
  end
end
