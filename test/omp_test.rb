require_relative 'helper'
require 'open3'
require 'rbconfig'

class OmpTest < DreamTest
  SPEC = JSON.parse(File.read(File.join(ROOT, 'spec/omp.json')))

  STUB_OMP_RPC = <<~'RUBY'
    require 'base64'
    require 'fileutils'
    require 'json'
    dir = ENV.fetch('STUB_DIR')
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, 'args.json'), JSON.generate(ARGV))
    $stdout.sync = true
    mode = ENV['STUB_MODE'] || 'ok'
    puts JSON.generate('type' => 'ready', 'protocolVersion' => 1)
    STDIN.each_line do |line|
      cmd = JSON.parse(line) rescue nil
      next unless cmd.is_a?(Hash)
      case cmd['type']
      when 'get_available_commands'
        commands = mode == 'missing_command' ? [] : [{'name' => 'dream-memory'}]
        puts JSON.generate('type' => 'response', 'id' => cmd['id'], 'command' => 'get_available_commands',
                           'success' => true, 'data' => {'commands' => commands})
      when 'prompt'
        File.open(File.join(dir, 'ops.log'), 'a') { |f| f.puts("prompt #{cmd['message']}") }
        if mode == 'missing_command'
          puts JSON.generate('type' => 'response', 'id' => cmd['id'], 'command' => 'prompt',
                             'success' => true, 'data' => {'agentInvoked' => true})
          next
        end
        parts = cmd['message'].to_s.split(/\s+/)
        if parts.length != 4 || parts[0] != '/dream-memory'
          puts JSON.generate('type' => 'response', 'id' => cmd['id'], 'command' => 'prompt',
                             'success' => true, 'data' => {'agentInvoked' => true})
          next
        end
        op = parts[1]
        req = JSON.parse(File.read(Base64.urlsafe_decode64(parts[2])))
        result = case op
        when 'status'
          {'backend' => 'mnemopi', 'active' => true, 'writable' => true, 'searchable' => true, 'workingCount' => 3}
        when 'search'
          rows = File.file?(File.join(dir, 'memory_rows.json')) ? JSON.parse(File.read(File.join(dir, 'memory_rows.json'))) : []
          {'backend' => 'mnemopi', 'query' => req['query'], 'count' => rows.length, 'items' => rows}
        when 'save'
          items = req['items'] || []
          File.open(File.join(dir, 'saves.json'), 'a') { |f| f.puts(JSON.generate(items)) } unless items.empty?
          items.map do |_item|
            if mode == 'fail_save'
              {'backend' => 'mnemopi', 'stored' => 0, 'ids' => [], 'message' => 'disk full'}
            else
              path = File.join(dir, 'next_ref')
              n = File.file?(path) ? File.read(path).to_i + 1 : 1
              File.write(path, n.to_s)
              {'backend' => 'mnemopi', 'stored' => 1, 'ids' => ["memory-ref-#{n}"]}
            end
          end
        end
        File.open(Base64.urlsafe_decode64(parts[3]), File::WRONLY | File::CREAT | File::EXCL, 0600) do |f|
          f.write(JSON.generate('ok' => true, 'result' => result))
        end
        puts JSON.generate('type' => 'response', 'id' => cmd['id'], 'command' => 'prompt',
                           'success' => true, 'data' => {'agentInvoked' => false})
      end
    end
  RUBY

  STUB_OMP_ASK = <<~'RUBY'
    require 'json'
    dir = ENV.fetch('STUB_DIR')
    File.write(File.join(dir, 'args.json'), JSON.generate(ARGV))
    File.write(File.join(dir, 'cwd'), Dir.pwd)
    File.write(File.join(dir, 'stdin'), STDIN.read)
    puts 'ANSWER'
  RUBY

  def setup_stub(source, name = 'stub-omp')
    @stub_dir = File.join(@dir, 'stub')
    FileUtils.mkdir_p(@stub_dir)
    path = File.join(@dir, name)
    File.write(path, "#!#{File.join('/usr', 'bin', 'env')} ruby\n#{source}", perm: 0755)
    path
  end

  def run_cmd(env, *argv, input: '')
    Open3.capture3(env, *argv, stdin_data: input)
  end

  def publish_report(report)
    JSON.parse(cli('report', '--date', report['date'], '--json', input: JSON.generate(report)))
  end

  def facts_json(date)
    JSON.parse(cli('facts', date, '--json'))
  end

  def run_memory(*args, mode: 'ok')
    env = {'HOME' => @dir, 'STUB_DIR' => @stub_dir, 'STUB_MODE' => mode}
    run_cmd(env, RbConfig.ruby, File.join(ROOT, 'omp/memory'), *args,
            '--config', @config, '--dream', File.join(ROOT, 'dream'), '--omp', @stub_omp,
            '--adapter-dir', File.join(@dir, 'adapter'), '--json')
  end

  def test_sessions_reader_filters_and_windows
    spec = SPEC['sessions']
    assert File.executable?(File.join(ROOT, spec['exe'])), 'sessions reader is executable'
    project = File.join(@dir, 'sessions', '--proj--')
    FileUtils.mkdir_p(project)
    c = spec['case']
    events = [
      {'type' => 'title', 'title' => 'x'},
      {'type' => 'session', 'id' => c['session_id'], 'cwd' => '/work/project', 'timestamp' => c['from']},
      {'type' => 'message', 'timestamp' => '2026-12-26T01:00:00Z', 'message' => {'role' => 'user', 'attribution' => 'user', 'content' => [{'type' => 'text', 'text' => 'owner question'}]}},
      {'type' => 'message', 'timestamp' => '2026-12-26T01:01:00Z', 'message' => {'role' => 'assistant', 'stopReason' => 'toolUse', 'content' => [{'type' => 'text', 'text' => 'thinking out loud'}, {'type' => 'toolCall', 'name' => 'read'}]}},
      {'type' => 'message', 'timestamp' => '2026-12-26T01:02:00Z', 'message' => {'role' => 'assistant', 'stopReason' => 'stop', 'content' => [{'type' => 'text', 'text' => 'final answer'}]}},
      {'type' => 'message', 'timestamp' => '2026-12-26T01:03:00Z', 'message' => {'role' => 'toolResult', 'isError' => true, 'toolName' => 'bash', 'content' => [{'type' => 'text', 'text' => 'bash failed'}]}},
      {'type' => 'message', 'timestamp' => '2026-12-26T01:04:00Z', 'message' => {'role' => 'assistant', 'errorMessage' => 'provider failed', 'stopReason' => 'error', 'content' => []}},
      {'type' => 'message', 'timestamp' => '2026-12-26T01:05:00Z', 'message' => {'role' => 'user', 'attribution' => 'agent', 'content' => [{'type' => 'text', 'text' => 'agent note'}]}},
      {'type' => 'message', 'timestamp' => '2026-12-25T23:59:59Z', 'message' => {'role' => 'user', 'content' => [{'type' => 'text', 'text' => 'too early'}]}},
      {'type' => 'message', 'timestamp' => '2026-12-27T00:00:00Z', 'message' => {'role' => 'user', 'content' => [{'type' => 'text', 'text' => 'too late'}]}}
    ]
    File.write(File.join(project, '2026-12-26T00-00-00-000Z_case.jsonl'),
               events.map { |event| JSON.generate(event) }.join("\n") + "\nnot-json\n")
    review_dir = File.join(@dir, 'sessions', '-')
    FileUtils.mkdir_p(review_dir)
    File.write(File.join(review_dir, '2026-12-26T00-00-00-000Z_review.jsonl'),
               JSON.generate({'type' => 'session', 'id' => 'review', 'cwd' => '/tmp/x/.dream-review', 'timestamp' => c['from']}) + "\n" +
               JSON.generate({'type' => 'message', 'timestamp' => '2026-12-26T02:00:00Z', 'message' => {'role' => 'user', 'content' => [{'type' => 'text', 'text' => 'dream review noise'}]}}) + "\n")
    out, err, status = run_cmd({'HOME' => @dir}, File.join(ROOT, spec['exe']), File.join(@dir, 'sessions'), '--from', c['from'], '--to', c['to'])
    assert_equal 0, status.exitstatus, err
    rows = out.lines.map { |line| JSON.parse(line) }
    assert_equal ['user', 'assistant', 'tool-error', 'assistant-error'], rows.map { |row| row['role'] }
    assert_equal ['owner question', 'final answer', 'bash failed', 'provider failed'], rows.map { |row| row['text'] }
    assert_equal rows.map { |row| row['time'] }.sort, rows.map { |row| row['time'] }
    assert rows.all? { |row| row['id'] == c['session_id'] }
    assert rows.all? { |row| row.keys.sort == spec['fields'].sort }
    refute out.include?('dream review noise')
    refute out.include?('too early')
    refute out.include?('too late')
    refute out.include?('agent note')
    refute out.include?('thinking out loud')
    _out, _err, bad = run_cmd({'HOME' => @dir}, File.join(ROOT, spec['exe']), File.join(@dir, 'sessions'))
    assert_equal 64, bad.exitstatus
  end

  def test_ask_wrapper_saves_review_chat_and_isolates_followups
    spec = SPEC['ask']
    stub = setup_stub(STUB_OMP_ASK)
    review = File.join(@dir, 'reviews')
    today = Time.now.utc.strftime('%Y-%m-%d')
    flags = spec['sample_flag_args']
    env = {'HOME' => @dir, 'OMP_BIN' => stub, 'STUB_DIR' => @stub_dir, 'DREAM_MODEL_STEP' => nil}
    review_env = env.merge(spec['step_env'] => spec['review_step'])
    out, err, status = run_cmd(review_env, RbConfig.ruby, File.join(ROOT, spec['exe']),
                               '--review-dir', review, *flags, input: spec['sample_prompt'])
    assert_equal 0, status.exitstatus, err
    assert_equal "ANSWER\n", out
    args = JSON.parse(File.read(File.join(@stub_dir, 'args.json')))
    spec['required_args'].each { |flag| assert_includes args, flag }
    assert_includes args, '--no-tools'
    assert_includes args, '--model'
    assert_includes args, '--max-time'
    refute_includes args.join(' '), spec['sample_prompt'].strip
    assert_equal spec['sample_prompt'], File.read(File.join(@stub_dir, 'stdin'))
    assert_equal File.realpath(File.join(review, '.dream-review')), File.realpath(File.read(File.join(@stub_dir, 'cwd')))
    session_file = File.join(review, "#{today}.session")
    first_id = File.read(session_file).strip
    assert_match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/, first_id)
    assert_equal first_id, args[args.index('--session-id') + 1]
    session_dir = args[args.index('--session-dir') + 1]
    spec['sessions_dir_parts'].each_cons(2) { |a, b| assert_includes session_dir, "#{a}/#{b}" }
    refute File.exist?(File.join(review, "#{today}.count"))

    out, err, status = run_cmd(env, RbConfig.ruby, File.join(ROOT, spec['exe']),
                               '--review-dir', review, *flags, input: spec['followup_prompts'].first)
    assert_equal 0, status.exitstatus, err
    assert_equal "ANSWER\n", out
    second_args = JSON.parse(File.read(File.join(@stub_dir, 'args.json')))
    second_id = second_args[second_args.index('--session-id') + 1]
    refute_equal first_id, second_id
    assert_equal first_id, File.read(session_file).strip
    assert_equal [session_file], Dir.glob(File.join(review, '*.session'))

    out, err, status = run_cmd(review_env, RbConfig.ruby, File.join(ROOT, spec['exe']),
                               '--review-dir', review, *flags, input: spec['followup_prompts'].last)
    assert_equal 0, status.exitstatus, err
    third_args = JSON.parse(File.read(File.join(@stub_dir, 'args.json')))
    third_id = third_args[third_args.index('--session-id') + 1]
    refute_equal first_id, third_id
    refute_equal second_id, third_id
    files = Dir.glob(File.join(review, '*.session')).sort
    assert_equal 2, files.length
    repeat = files.find { |path| path != session_file }
    assert_match(/\A\d{4}-\d{2}-\d{2}-\d{12}\.session\z/, File.basename(repeat))
    assert_equal third_id, File.read(repeat).strip
    assert_equal first_id, File.read(session_file).strip
    refute File.exist?(File.join(review, "#{today}.count"))

    _out, _err, bad = run_cmd(env, RbConfig.ruby, File.join(ROOT, spec['exe']), '--review-dir', review, '--no-tools')
    assert_equal spec['usage_code'], bad.exitstatus
    _out, _err, bad = run_cmd(env, RbConfig.ruby, File.join(ROOT, spec['exe']), '--review-dir', review, 'prompt in argv')
    assert_equal spec['usage_code'], bad.exitstatus
    _out, _err, bad = run_cmd(env.merge('OMP_BIN' => File.join(@dir, 'missing-omp')), RbConfig.ruby,
                              File.join(ROOT, spec['exe']), '--review-dir', review)
    assert_equal spec['missing_bin_code'], bad.exitstatus
  end

  def test_extension_warnings_and_undo_dispatch
    out, err, status = run_cmd({'HOME' => @dir, 'OMP_DREAM_SETTINGS' => @config, 'OMP_DREAM_BRIDGE' => nil},
                               'node', File.join(ROOT, 'test/extension.mjs'))
    assert status.success?, err
    assert_equal [['review', 'warning'], [SPEC['status']['fallback'], 'warning'],
                  [SPEC['status']['fallback'], 'warning']], JSON.parse(out)
  end

  def test_core_lists_include_report_hash_and_date
    report = SPEC['memory']['report']
    published = publish_report(report)
    proposals = JSON.parse(cli('proposals', report['date'], '--json'))
    cli_fields = SPEC['memory']['cli']['proposal_row_fields']
    assert_equal 1, proposals.length
    cli_fields.each { |field| assert proposals.first.key?(field), "proposal row has #{field}" }
    assert_equal published['report_hash'], proposals.first['report_hash']
    assert_equal report['date'], proposals.first['date']
    facts = facts_json(report['date'])
    SPEC['memory']['cli']['fact_row_fields'].each do |field|
      assert facts.all? { |row| row.key?(field) }, "fact row has #{field}"
    end
    assert facts.all? { |row| row['report_hash'] == published['report_hash'] && row['date'] == report['date'] }
    updates = [{'id' => 'f1', 'state' => 'saved', 'memory_ref' => 'ref-1'}]
    updated = JSON.parse(cli('facts', 'done', report['date'], '--json', input: JSON.generate(updates)))
    row = updated.find { |item| item['id'] == 'f1' }
    assert_equal 'saved', row['memory_state']
    assert_equal 'ref-1', row['memory_ref']
  end

  def test_memory_review_finds_duplicates_and_stale
    @stub_omp = setup_stub(STUB_OMP_RPC)
    review = SPEC['memory']['review']
    File.write(File.join(@stub_dir, 'memory_rows.json'), JSON.generate(review['items']))
    out, err, status = run_memory('review', '--query', review['queries'].first, '--stale-days', review['stale_days'].to_s)
    assert_equal 0, status.exitstatus, err
    result = JSON.parse(out)
    assert_equal 1, result['format']
    rows = result['rows'].to_h { |row| [row['id'], row] }
    review['expected'].each do |id, expected|
      assert_equal expected['reasons'], rows[id]['reasons'], "reasons for #{id}"
      assert_equal expected['duplicates'], rows[id]['duplicates'], "duplicates for #{id}" if expected['duplicates']
      assert rows[id]['age_days'] > review['stale_days'], "stale age for #{id}" if expected['stale']
    end
    args = JSON.parse(File.read(File.join(@stub_dir, 'args.json')))
    assert_includes args, '--mode'
    assert_includes args, 'rpc'
    assert_includes args, '--no-ui'
    assert_includes args, '--extension'
    assert_includes args, '--no-session'
  end

  def test_memory_save_records_references_and_failures
    report = SPEC['memory']['report']
    published = publish_report(report)
    @stub_omp = setup_stub(STUB_OMP_RPC)
    out, err, status = run_memory('save', report['date'])
    assert_equal 0, status.exitstatus, err
    result = JSON.parse(out)
    assert_equal 2, result['saved'].length
    refs = result['saved'].to_h { |item| [item['id'], item['memory_ref']] }
    facts = facts_json(report['date'])
    facts.each do |row|
      assert_equal 'saved', row['memory_state']
      assert_equal refs[row['id']], row['memory_ref']
      assert_equal published['report_hash'], row['report_hash']
    end
    saves = File.readlines(File.join(@stub_dir, 'saves.json')).map { |line| JSON.parse(line) }.flatten
    assert_equal SPEC['memory']['save_requests']['expected_count'], saves.length
    first = saves.find { |item| item['context'].end_with?('#f1') }
    assert_equal 'dream', first['source']
    assert_equal "#{report['facts'][0]['exact_text']}\n\n#{SPEC['memory']['save_requests']['expected_mark_f1']}", first['content']

    out, err, status = run_memory('save', report['date'])
    assert_equal 0, status.exitstatus, err
    assert_equal [], JSON.parse(out)['saved']

    report2 = report.merge('date' => '2026-12-27')
    report2['facts'] = [{'id' => 'f3', 'exact_text' => 'A new fact.', 'quote' => 'a new fact'}]
    publish_report(report2)
    File.write(File.join(@stub_dir, 'saves.json'), '')
    out, _err, status = run_memory('save', report2['date'], mode: 'fail_save')
    assert_equal 1, status.exitstatus
    failed_rows = JSON.parse(out)['failed']
    assert_equal ['f3'], failed_rows.map { |row| row['id'] }
    assert_equal 'failed', facts_json(report2['date']).first['memory_state']
  end

  def test_memory_undo_unmerged
    report = SPEC['memory']['report']
    publish_report(report)
    @stub_omp = setup_stub(STUB_OMP_RPC)
    _out, err, status = run_memory('save', report['date'])
    assert_equal 0, status.exitstatus, err
    rows = SPEC['memory']['rows']
    undo = SPEC['memory']['undo']

    File.write(File.join(@stub_dir, 'memory_rows.json'), JSON.generate([rows['unmerged']]))
    File.write(File.join(@stub_dir, 'ops.log'), '')
    out, err, status = run_memory('undo', report['date'], '--fact', 'f1')
    assert_equal 0, status.exitstatus, err
    plan = JSON.parse(out)
    assert_equal 'ok', plan['status']
    assert_equal undo['unmerged']['invalidate'].first['memory_id'], plan['invalidate'].first['memory_id']
    assert_equal undo['unmerged']['invalidate'].first['reason'], plan['invalidate'].first['reason']
    assert_equal [], plan['resave']
    refute File.read(File.join(@stub_dir, 'ops.log')).include?('/dream-memory save')

    out, err, status = run_memory('undo-finish', report['date'], '--fact', 'f1')
    assert_equal 0, status.exitstatus, err
    finished = JSON.parse(out)
    assert_equal 'ok', finished['status']
    assert_equal ['f1'], finished['undone']
    by_id = facts_json(report['date']).to_h { |row| [row['id'], row] }
    assert_equal 'undone', by_id['f1']['memory_state']
    assert_equal 'saved', by_id['f2']['memory_state']
  end

  def test_memory_undo_merged_with_resave
    report = SPEC['memory']['report']
    publish_report(report)
    @stub_omp = setup_stub(STUB_OMP_RPC)
    _out, err, status = run_memory('save', report['date'])
    assert_equal 0, status.exitstatus, err
    rows = SPEC['memory']['rows']
    undo = SPEC['memory']['undo']

    File.write(File.join(@stub_dir, 'memory_rows.json'), JSON.generate([rows['merged']]))
    out, err, status = run_memory('undo', report['date'], '--fact', 'f1')
    assert_equal 0, status.exitstatus, err
    plan = JSON.parse(out)
    assert_equal undo['merged']['invalidate'].first['memory_id'], plan['invalidate'].first['memory_id']
    assert_equal 'merged', plan['invalidate'].first['reason']
    assert_equal undo['merged']['resave_ids'], plan['resave'].map { |item| item['id'] }
    assert_equal "#{report['facts'][1]['exact_text']}\n\n#{SPEC['memory']['save_requests']['expected_mark_f2']}", plan['resave'].first['content']
    out, err, status = run_memory('undo-finish', report['date'], '--fact', 'f1')
    assert_equal 0, status.exitstatus, err
    finished = JSON.parse(out)
    assert_equal ['f2'], finished['resaved'].map { |item| item['id'] }
    by_id = facts_json(report['date']).to_h { |row| [row['id'], row] }
    assert_equal 'undone', by_id['f1']['memory_state']
    assert_equal 'saved', by_id['f2']['memory_state']
    assert_equal finished['resaved'].first['memory_ref'], by_id['f2']['memory_ref']
  end

  def test_memory_undo_refuses_mixed_merged_row
    report = SPEC['memory']['report']
    publish_report(report)
    @stub_omp = setup_stub(STUB_OMP_RPC)
    _out, err, status = run_memory('save', report['date'])
    assert_equal 0, status.exitstatus, err
    before = facts_json(report['date'])
    rows = SPEC['memory']['rows']
    undo = SPEC['memory']['undo']
    File.write(File.join(@stub_dir, 'memory_rows.json'), JSON.generate([rows['mixed']]))
    File.write(File.join(@stub_dir, 'ops.log'), '')
    File.write(File.join(@stub_dir, 'saves.json'), '')
    out, err, status = run_memory('undo', report['date'], '--fact', 'f1')
    assert_equal undo['mixed_exit'], status.exitstatus
    refusal = JSON.parse(out)
    assert_equal 'refused', refusal['status']
    assert_equal undo['mixed_reason'], refusal['reason']
    assert_equal undo['mixed_invalidate'], refusal['invalidate']
    assert_equal undo['mixed_resave'], refusal['resave']
    assert_includes err, 'refused'
    refute File.read(File.join(@stub_dir, 'ops.log')).include?('/dream-memory save')
    assert_equal '', File.read(File.join(@stub_dir, 'saves.json'))
    assert_equal before.map { |row| [row['id'], row['memory_state'], row['memory_ref']] },
                 facts_json(report['date']).map { |row| [row['id'], row['memory_state'], row['memory_ref']] }
    out, err, status = run_memory('undo-finish', report['date'], '--fact', 'f1')
    assert_equal undo['mixed_exit'], status.exitstatus
    assert_includes err, 'no undo plan'
    File.write(File.join(@stub_dir, 'memory_rows.json'), JSON.generate([rows['mark_only']]))
    out, err, status = run_memory('undo', report['date'], '--fact', 'f1')
    assert_equal undo['mixed_exit'], status.exitstatus
    refusal = JSON.parse(out)
    assert_equal 'mixed', refusal['reason']
    assert_equal [], refusal['invalidate']
    assert_includes err, 'refused'
  end

  def test_memory_refuses_when_bridge_command_is_missing
    @stub_omp = setup_stub(STUB_OMP_RPC)
    review = SPEC['memory']['review']
    File.write(File.join(@stub_dir, 'memory_rows.json'), JSON.generate(review['items']))
    File.write(File.join(@stub_dir, 'ops.log'), '')
    _out, err, status = run_memory('review', '--query', review['queries'].first, mode: 'missing_command')
    assert_equal 1, status.exitstatus
    assert_includes err, 'refusing'
    refute File.read(File.join(@stub_dir, 'ops.log')).include?('prompt ')
  end
end
