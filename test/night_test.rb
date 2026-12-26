require_relative 'helper'

class NightTest < DreamTest
  CASES = JSON.parse(File.read(File.join(ROOT, 'spec/night.json')))
  CONTRACT = JSON.parse(File.read(File.join(ROOT, 'spec/contract.json')))

  def setup
    super
    File.write(File.join(@cfg['sessions_dir'], 'review.md'), CASES['lesson'] + "\n")
  end

  def test_explicit_settings_and_exit_contract
    _, err, status = Open3.capture3({'DREAM_CONFIG' => @config}, File.join(ROOT, 'dream'), 'status')
    assert_equal 78, status.exitstatus
    assert_includes err, '--config'
    assert_equal File.read(File.join(ROOT, 'spec/exit-codes')), cli('help', 'exits')
    original = @cfg.dup
    CASES['settings_errors'].each do |fields|
      @cfg = original.dup
      configure(fields)
      cli('status', code: 78)
      assert_includes @stderr, fields.keys.first
    end
  end

  def test_readme_in_a_folder_without_omp
    %w[dream lib spec example-config.yml].each { |name| FileUtils.cp_r(File.join(ROOT, name), @dir) }
    FileUtils.mkdir_p(File.join(@dir, 'example'))
    %w[model.rb sessions].each { |name| FileUtils.cp_r(File.join(ROOT, 'example', name), File.join(@dir, 'example')) }
    out, err, status = Open3.capture3({'HOME' => @dir}, './dream', 'run', '--config', 'example-config.yml', chdir: @dir)
    assert status.success?, err
    assert_includes File.read(out.lines.first.chomp), CASES['lesson']
  end

  def test_blocks_chain_and_memory_updates
    rows = cli('sessions', '--json')
    digest = cli('digest', '--json', input: rows)
    answer = cli('ask', input: JSON.parse(digest)['text'])
    proposed = cli('propose', '--json', input: digest)
    assert_equal JSON.parse(answer)['facts'], JSON.parse(proposed)['facts']
    checked = cli('check', '--json', input: proposed)
    result = JSON.parse(cli('report', '--json', input: checked))
    date = result['date']
    path = File.join(@cfg['report_dir'], date + '.json')
    original = File.read(path)
    assert_equal CONTRACT['report'].sort, JSON.parse(original).keys.sort
    assert_equal Digest::SHA256.hexdigest(original), result['report_hash']
    assert_equal [], JSON.parse(cli('proposals', 'newest', '--json'))
    assert_equal 'open', JSON.parse(cli('facts', date, '--json')).first['memory_state']
    cli('facts', 'done', date, input: CASES['fact_updates'].to_json)
    cli('facts', 'done', date, input: CASES['invalid_updates'].to_json, code: 78)
    fact = JSON.parse(cli('facts', '--json')).first
    assert_equal 'saved', fact['memory_state']
    assert_equal 'example', fact['memory_ref']
    assert_equal original, File.read(path)
    cli('report', '--date', date, input: JSON.parse(checked).merge('lessons' => ['Changed']).to_json, code: 2)
    assert_equal original, File.read(path)
  end

  def test_failure_is_local_and_does_not_consume_window
    through = File.join(@cfg['data_dir'], 'state', 'through')
    model = @cfg['model_cmd']
    CASES['failures'].each do |item|
      configure('model_cmd' => [RbConfig.ruby, '-e', item['script']], 'timeout' => 1)
      cli('run', code: item['code'])
      refute File.exist?(through)
      status = JSON.parse(cli('status', '--json', code: 1))
      assert_equal CONTRACT['status'].sort, status.keys.sort
      assert_equal 'attention', status['state']
    end
    configure('model_cmd' => model)
    result = JSON.parse(cli('run', '--json'))
    assert_equal result['to'], File.read(through)
    assert_includes File.read(result['report']), CASES['lesson']
    entries = cli('log', '--json', '--run', result['run']).lines.map { |line| JSON.parse(line) }
    assert_equal CONTRACT['log'].sort, entries.last.keys.sort
    assert entries.all? { |row| row['run'] == result['run'] }
    Dream.lock(File.join(@cfg['data_dir'], 'state', 'night.lock')) { cli('run', code: 75) }
    assert_equal result['to'], File.read(through)
    File.write(File.join(@cfg['sessions_dir'], 'repeat.md'), CASES['lesson'])
    second = JSON.parse(cli('run', '--json'))
    assert_equal result['to'], second['from']
    refute_equal result['report'], second['report']
    assert File.exist?(result['report'])
    assert_equal second['date'], JSON.parse(cli('facts', 'newest', '--json')).first['date']
  end

  def test_malformed_rows_do_not_hide_good_sessions
    File.write(File.join(@cfg['sessions_dir'], 'broken.jsonl'), "{invalid\n")
    result = JSON.parse(cli('run', '--json'))
    text = File.read(result['report'])
    assert_includes text, 'broken.jsonl'
    assert_includes text, CASES['lesson']
  end

  def test_damaged_records_do_not_hide_healthy_status
    report = JSON.parse(File.read(File.join(ROOT, 'spec/review.json')))['report']
    result = JSON.parse(cli('report', '--json', input: report.to_json))
    state = File.join(@cfg['data_dir'], 'state')
    File.write(File.join(state, 'failure.json'), '[')
    File.write(File.join(state, result['report_hash'] + '.json'), 'false')
    status = JSON.parse(cli('status', '--json', code: 1))
    ids = status['messages'].map { |row| row['id'] }
    assert_includes ids, 'unreadable:failure'
    assert_includes ids, 'unreadable:facts'
    assert_includes ids, "open:#{result['report_hash']}"
    File.write(File.join(@cfg['report_dir'], result['date'] + '.json'), '{')
    status = JSON.parse(cli('status', '--json', code: 1))
    assert_includes status['messages'].map { |row| row['id'] }, 'unreadable:report'
  end

  def test_commands_without_shell_interpolation
    path = File.join(@dir, 'unwanted')
    configure('model_cmd' => ["touch #{path}"])
    cli('ask', code: 78)
    refute File.exist?(path)
  end

  def test_history_scan_catches_removed_addresses_in_sha256_repositories
    git = lambda do |*args|
      out, err, status = Open3.capture3('git', *args, chdir: @dir)
      assert status.success?, err
      out.strip
    end
    git.call('init', '--quiet', '--object-format=sha256')
    path = File.join(@dir, 'sample')
    address = ['sample', 'example.com'].join('@')
    File.write(path, address)
    git.call('add', 'sample')
    git.call('commit', '-qm', 'first revision')
    original = git.call('rev-parse', 'HEAD')
    File.write(path, 'public')
    git.call('commit', '-qam', 'replace address')
    out, err, status = Open3.capture3(File.join(ROOT, 'test/pre-push'), 'HEAD', chdir: @dir)
    assert_equal 1, status.exitstatus
    assert_includes err, "#{original}:sample:1"
    refute_includes out + err, address
  end
  def test_private_addresses_are_not_echoed
    address = ['sample', 'example.com'].join('@')
    File.write(File.join(@dir, 'sample'), address)
    out, err, status = Open3.capture3(RbConfig.ruby, File.join(ROOT, 'test/privacy.rb'), chdir: @dir)
    assert_equal 1, status.exitstatus
    assert_includes err, 'sample:1'
    refute_includes out + err, address
  end
end
