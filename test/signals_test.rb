require_relative 'helper'
require 'timeout'

class SignalsTest < DreamTest
  SPEC = JSON.parse(File.read(File.join(__dir__, '..', 'spec', 'signals.json')))

  def report_from(item)
    {
      'format' => 1,
      'date' => item['date'],
      'lessons' => ['sample lesson'],
      'proposals' => item['proposals'],
      'facts' => item['facts'],
      'skipped' => []
    }
  end

  def status_for(item)
    Dream::Signals.status(@cfg, report_from(item), item['hash'], item['states'], item['facts'], item['failure'])
  end

  def log_file
    File.join(@cfg['data_dir'], *SPEC['log']['path'].split('/'))
  end

  def json_lines(text)
    text.lines.map { |line| JSON.parse(line) }
  end

  def alert_command(output, marker = nil)
    script = File.join(@dir, 'alert.rb')
    File.write(script, <<~'RUBY')
      fail_until = ARGV[1]
      exit 1 if fail_until && !File.exist?(fail_until)
      File.open(ARGV[0], 'a') { |file| file.write(STDIN.read) }
    RUBY
    command = [RbConfig.ruby, script, output]
    command << marker if marker
    command
  end

  def test_status_without_report_is_ok
    status = Dream::Signals.status(@cfg, nil, nil, {}, [], nil)
    expected = SPEC['cases']['no_report']
    assert_equal SPEC['status']['fields'], status.keys
    assert_equal SPEC['format'], status['format']
    assert_equal SPEC['program'], status['program']
    assert_equal 'ok', status['state']
    assert_equal expected['facts'], status['facts']
    assert_equal expected['messages'], status['messages']
    assert_equal SPEC['status']['fact_fields'], status['facts'].first.keys
  end

  def test_status_attention_counts_messages_and_hides_private_content
    item = SPEC['cases']['attention']
    report = report_from(item)
    status = status_for(item)
    assert_equal item['expected_state'], status['state']
    assert_equal item['expected_facts'], status['facts']
    assert_equal item['expected_messages'], status['messages']
    status['messages'].each { |message| assert_equal SPEC['status']['message_fields'], message.keys }
    dump = JSON.generate(status)
    private_samples = report['proposals'].flat_map { |p| [p['change'], p['reason'], *p['quotes']] } +
                      report['facts'].flat_map { |f| [f['exact_text'], f['quote']] } +
                      report['lessons']
    private_samples.each { |sample| refute_includes dump, sample }
  end

  def test_status_plural_default_state_and_failure_without_detail
    item = SPEC['cases']['plural']
    status = status_for(item)
    assert_equal item['expected_state'], status['state']
    assert_equal item['expected_facts'], status['facts']
    assert_equal item['expected_messages'], status['messages']
  end

  def test_status_resolved_is_ok
    item = SPEC['cases']['resolved']
    status = status_for(item)
    assert_equal item['expected_state'], status['state']
    assert_equal item['expected_facts'], status['facts']
    assert_equal item['expected_messages'], status['messages']
  end

  def test_status_redacts_failure_text
    sample = SPEC['samples']
    failure = {'time' => '2026-12-26T05:00:00Z', 'code' => 1, 'text' => sample['sanitize_input']}
    status = Dream::Signals.status(@cfg, report_from(SPEC['cases']['resolved']), 'abc', {}, [], failure)
    dump = JSON.generate(status)
    sample['forbidden'].each { |secret| refute_includes dump, secret }
    assert_includes dump, sample['required']
    message = status['messages'].find { |m| m['id'] == 'run-failed' }
    refute_nil message
    refute_includes message['text'], "\n"
    assert_includes message['text'], sample['required']
  end

  def test_status_uses_calendar_day_for_since_with_repeated_run_date
    item = SPEC['cases']['suffixed_date']
    status = status_for(item)
    assert_equal item['expected_state'], status['state']
    assert_equal item['expected_facts'], status['facts']
    assert_equal item['expected_messages'], status['messages']
    message = status['messages'].first
    assert_equal "#{item['date'][0, 10]}T00:00:00Z", message['since']
  end

  def test_failure_message_id_is_stable_and_alerts_once
    report = {'format' => 1, 'date' => '2026-12-26', 'lessons' => [], 'proposals' => [], 'facts' => [], 'skipped' => []}
    first = Dream::Signals.status(@cfg, report, 'h', {}, [],
                                  {'time' => '2026-12-26T03:00:00Z', 'code' => 1, 'text' => 'first failure'})
    second = Dream::Signals.status(@cfg, report, 'h', {}, [],
                                   {'time' => '2026-12-27T03:00:00Z', 'code' => 1, 'text' => 'second failure'})
    assert_equal 'run-failed', first['messages'].first['id']
    assert_equal first['messages'].first['id'], second['messages'].first['id']
    out = File.join(@dir, 'failure.out')
    configure('alert' => alert_command(out))
    Dream::Signals.alerts(@cfg, first)
    Dream::Signals.alerts(@cfg, second)
    lines = json_lines(File.read(out))
    assert_equal 1, lines.length
    assert_equal SPEC['alerts']['events'].first, lines.first['event']
    assert_equal 'run-failed', lines.first['id']
    cleared = Dream::Signals.status(@cfg, report, 'h', {}, [], nil)
    Dream::Signals.alerts(@cfg, cleared)
    ended = json_lines(File.read(out))
    assert_equal 2, ended.length
    assert_equal SPEC['alerts']['events'].last, ended.last['event']
    assert_equal 'run-failed', ended.last['id']
  end

  def test_alerts_deliver_once_retry_and_end
    item = SPEC['cases']['attention']
    status = status_for(item)
    out = File.join(@dir, 'alerts.out')
    marker = File.join(@dir, 'alerts.ok')
    configure('alert' => alert_command(out, marker))
    Dream::Signals.alerts(@cfg, status)
    refute File.exist?(out), 'failing alert must not record delivery'
    state_path = File.join(@cfg['data_dir'], *SPEC['alerts']['state_file'].split('/'))
    lock_path = File.join(@cfg['data_dir'], *SPEC['alerts']['lock_file'].split('/'))
    assert File.exist?(lock_path)
    state = JSON.parse(File.read(state_path))
    assert_equal SPEC['alerts']['format'], state['format']
    assert_equal status['messages'].map { |m| m['id'] }.sort, state['active'].keys.sort
    assert_equal status['messages'].length, state['pending'].length

    File.write(marker, 'ok')
    Dream::Signals.alerts(@cfg, status)
    lines = json_lines(File.read(out))
    assert_equal status['messages'].length, lines.length
    lines.each_with_index do |line, index|
      message = status['messages'][index]
      assert_equal SPEC['alerts']['fields'], line.keys
      assert_equal SPEC['alerts']['format'], line['format']
      assert_equal SPEC['alerts']['program'], line['program']
      assert_equal SPEC['alerts']['events'].first, line['event']
      assert_equal message['id'], line['id']
      assert_equal message['text'], line['text']
      assert_equal message['do'], line['do']
      assert_equal message['since'], line['since']
    end

    Dream::Signals.alerts(@cfg, status)
    assert_equal status['messages'].length, json_lines(File.read(out)).length

    empty = Dream::Signals.status(@cfg, nil, nil, {}, [], nil)
    Dream::Signals.alerts(@cfg, empty)
    ended = json_lines(File.read(out)).drop(lines.length)
    assert_equal status['messages'].map { |m| m['id'] }.sort, ended.map { |e| e['id'] }.sort
    ended.each do |line|
      assert_equal SPEC['alerts']['fields'], line.keys
      assert_equal SPEC['alerts']['format'], line['format']
      assert_equal SPEC['alerts']['program'], line['program']
      assert_equal SPEC['alerts']['events'].last, line['event']
    end
  end

  def test_alerts_keep_begin_before_end_queued_until_delivery_works
    message = SPEC['cases']['attention']['expected_messages'].first
    status = {'format' => 1, 'program' => SPEC['program'], 'state' => 'attention', 'facts' => [], 'messages' => [message]}
    empty = {'format' => 1, 'program' => SPEC['program'], 'state' => 'ok', 'facts' => [], 'messages' => []}
    out = File.join(@dir, 'queue.out')
    marker = File.join(@dir, 'queue.ok')
    configure('alert' => alert_command(out, marker))
    Dream::Signals.alerts(@cfg, status)
    Dream::Signals.alerts(@cfg, empty)
    refute File.exist?(out)

    File.write(marker, 'ok')
    Dream::Signals.alerts(@cfg, empty)
    lines = json_lines(File.read(out))
    assert_equal SPEC['alerts']['events'], lines.map { |line| line['event'] }
    assert_equal [message['id'], message['id']], lines.map { |line| line['id'] }
    assert_equal [message['text'], message['text']], lines.map { |line| line['text'] }
  end

  def test_alerts_without_command_does_nothing
    configure('alert' => nil)
    status = status_for(SPEC['cases']['attention'])
    assert_nil Dream::Signals.alerts(@cfg, status)
    state_path = File.join(@cfg['data_dir'], *SPEC['alerts']['state_file'].split('/'))
    refute File.exist?(state_path)
  end

  def test_log_record_and_filters
    Dream::Signals.record(@cfg, 'r1', 'info', 'run', 'first message')
    Dream::Signals.record(@cfg, 'r1', 'warning', 'check', 'second message')
    Dream::Signals.record(@cfg, 'r2', 'error', 'apply', 'third message')
    assert_equal 0600, File.stat(log_file).mode & 0777
    entries = json_lines(File.read(log_file))
    assert_equal 3, entries.length
    entries.each do |entry|
      assert_equal SPEC['log']['fields'], entry.keys
      assert_equal SPEC['format'], entry['format']
      assert_includes SPEC['log']['levels'], entry['level']
      assert_match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}/, entry['time'])
    end

    out, = capture_io { Dream::Signals.log(@cfg, 2, nil, false, true) }
    assert_equal ['second message', 'third message'], json_lines(out).map { |e| e['text'] }
    out, = capture_io { Dream::Signals.log(@cfg, nil, 'r1', false, true) }
    assert_equal ['first message', 'second message'], json_lines(out).map { |e| e['text'] }
    out, = capture_io { Dream::Signals.log(@cfg, 1, 'r1', false, true) }
    assert_equal ['second message'], json_lines(out).map { |e| e['text'] }

    result = nil
    out, = capture_io { result = Dream::Signals.log(@cfg, 1, 'r2', false, false) }
    assert_equal '', result
    last = entries.last
    expected = SPEC['log']['plain'].gsub(/%\{(\w+)\}/) { last[$1].to_s }
    assert_equal expected + "\n", out
  end

  def test_log_without_file_prints_nothing
    out, = capture_io { assert_equal '', Dream::Signals.log(@cfg, nil, nil, false, true) }
    assert_equal '', out
  end

  def test_log_rejects_bad_last_and_bad_level
    ['0', 0, -1, 'x'].each do |bad|
      error = assert_raises(Dream::Error) { Dream::Signals.log(@cfg, bad, nil, false, true) }
      assert_equal SPEC['log']['bad_last_code'], error.code
    end
    error = assert_raises(Dream::Error) { Dream::Signals.record(@cfg, 'r1', 'debug', 'run', 'text') }
    assert_equal SPEC['log']['bad_level_code'], error.code
  end

  def test_record_redacts_secrets_and_caps_text
    sample = SPEC['samples']
    limit = SPEC['log']['text_limit']
    text = sample['sanitize_input'] + "\n" + sample['long_text_char'] * (limit + 50)
    Dream::Signals.record(@cfg, 'r1', 'error', 'ask', text)
    raw = File.read(log_file)
    assert_equal 1, raw.lines.length
    sample['forbidden'].each { |secret| refute_includes raw, secret }
    assert_includes raw, sample['required']
    entry = JSON.parse(raw)
    refute_includes entry['text'], "\n"
    assert_operator entry['text'].length, :<=, limit
    assert entry['text'].end_with?(SPEC['log']['cut_suffix'])
    out, = capture_io { Dream::Signals.log(@cfg, nil, 'r1', false, false) }
    sample['forbidden'].each { |secret| refute_includes out, secret }
  end

  def test_record_prunes_entries_older_than_log_days
    configure('log_days' => 7)
    now = Time.now.utc
    old_entry = {'format' => 1, 'time' => (now - 8 * 86400).iso8601(6), 'level' => 'info',
                 'run' => 'old', 'block' => 'run', 'text' => 'old entry'}
    recent_entry = {'format' => 1, 'time' => (now - 2 * 86400).iso8601(6), 'level' => 'info',
                    'run' => 'recent', 'block' => 'run', 'text' => 'recent entry'}
    FileUtils.mkdir_p(File.dirname(log_file))
    File.write(log_file, [old_entry, recent_entry].map { |e| JSON.generate(e) + "\n" }.join, perm: 0600)
    Dream::Signals.record(@cfg, 'new', 'info', 'run', 'new entry')
    entries = json_lines(File.read(log_file))
    assert_equal ['recent', 'new'], entries.map { |entry| entry['run'] }
  end

  def test_log_follow_prints_existing_and_new_matching_lines
    Dream::Signals.record(@cfg, 'r1', 'info', 'run', 'before follow')
    lib = File.expand_path('../lib', __dir__)
    script = "require 'dream'; begin; Dream::Signals.log({'data_dir' => ARGV[0], 'log_days' => 30}, nil, 'r1', true, true); rescue Interrupt; end"
    stdin, stdout, wait = Open3.popen2(RbConfig.ruby, '-I', lib, '-e', script, @cfg['data_dir'])
    stdin.close
    begin
      first = Timeout.timeout(5) { stdout.gets }
      refute_nil first
      assert_equal 'before follow', JSON.parse(first)['text']
      Dream::Signals.record(@cfg, 'r1', 'info', 'run', 'after follow')
      Dream::Signals.record(@cfg, 'r2', 'info', 'run', 'other run')
      second = Timeout.timeout(5) { stdout.gets }
      assert_equal 'after follow', JSON.parse(second)['text']
      Process.kill('INT', wait.pid)
      status = Timeout.timeout(5) { wait.value }
      assert status.success?, status.inspect
    ensure
      if wait.alive?
        Process.kill('KILL', wait.pid) rescue nil
        wait.join
      end
      stdout.close unless stdout.closed?
    end
  end

  def test_cli_status_json_without_report
    out = cli('status', '--json', code: 0)
    status = JSON.parse(out)
    expected = SPEC['cases']['no_report']
    assert_equal SPEC['format'], status['format']
    assert_equal SPEC['program'], status['program']
    assert_equal 'ok', status['state']
    assert_equal expected['facts'], status['facts']
    assert_equal expected['messages'], status['messages']
  end

  def test_cli_log_json_filters_by_run
    Dream::Signals.record(@cfg, 'r1', 'info', 'run', 'first')
    Dream::Signals.record(@cfg, 'r2', 'warning', 'check', 'second')
    out = cli('log', '--json', '--run', 'r1', code: 0)
    entries = json_lines(out)
    assert_equal 1, entries.length
    assert_equal 'first', entries.first['text']
    refute_includes out, 'second'
  end
end
