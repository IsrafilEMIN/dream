require_relative 'helper'
require 'rbconfig'
require 'fileutils'
require 'digest'

class OwnerTest < DreamTest
  SPEC = JSON.parse(File.read(File.join(__dir__, '..', 'spec', 'owner.json')))
  CODES = SPEC['security_codes']

  def load_config
    Dream::Settings.load(@config)
  end

  def report_hash(report)
    Digest::SHA256.hexdigest(JSON.generate(report))
  end

  def fresh_report(rev, updates = {})
    report = JSON.parse(JSON.generate(SPEC['report']))
    report['proposals'].each do |proposal|
      proposal['base_rev'] = rev
      proposal.merge!(updates)
    end
    report
  end

  def proposal(fields = {})
    item = JSON.parse(JSON.generate(SPEC['template']))
    item['base_rev'] = fields.delete('base_rev') || item['base_rev']
    item.merge(fields)
  end

  def multi_report(rev, list)
    report = fresh_report(rev)
    report['proposals'] = list.map do |item|
      base = proposal('base_rev' => rev)
      base.merge(item)
    end
    report
  end

  def run_git(repo, *args)
    out, err, status = Open3.capture3('git', '-C', repo, *args)
    raise "git failed: #{err}" unless status.success?
    out
  end

  def repo_with(files, name = 'target', origin = true)
    repo = File.join(@dir, name)
    FileUtils.mkdir_p(repo)
    run_git(repo, 'init', '-q')
    files.each do |path, text|
      full = File.join(repo, path)
      FileUtils.mkdir_p(File.dirname(full))
      File.binwrite(full, text)
    end
    run_git(repo, 'add', '.')
    run_git(repo, '-c', 'user.name=Test', '-c', 'user.email=test', 'commit', '-q', '-m', 'initial')
    remote = nil
    if origin
      remote = File.join(@dir, "#{name}-remote.git")
      _, err, status = Open3.capture3('git', 'init', '--bare', '-q', remote)
      raise "bare init failed: #{err}" unless status.success?
      run_git(repo, 'remote', 'add', 'origin', remote)
    end
    [repo, run_git(repo, 'rev-parse', 'HEAD').strip, remote]
  end

  def target(repo)
    SPEC['target'].merge('path' => repo, 'files' => SPEC['target']['files'].dup)
  end

  def configure_target(repo, extra = {})
    configure({'targets' => [target(repo)]}.merge(extra))
  end

  def refusal(code = CODES['refused'])
    error = assert_raises(Dream::Error) { yield }
    assert_equal code, error.code, error.message
    error
  end

  def files_in_head(repo, commit = 'HEAD')
    run_git(repo, 'show', '--pretty=format:', '--name-only', commit).lines.map(&:strip).reject(&:empty?)
  end

  def test_states_without_summary_or_parent_returns_empty
    c = load_config
    assert_equal({}, Dream::Owner.states(c, report_hash(fresh_report('a' * 40))))
    missing = File.join(@dir, 'missing', 'dream.json')
    configure('summary_file' => missing)
    c = load_config
    assert_equal({}, Dream::Owner.states(c, 'any-hash'))
    refute Dir.exist?(File.dirname(missing))
    assert_equal({}, Dream::Owner.states(c, nil))
  end

  def test_decide_records_partial_states_and_publishes_minimal_summary
    c = load_config
    second = SPEC['second']
    report = multi_report('a' * 40, [
                            {'id' => 'p1'},
                            {'id' => second['id'], 'file' => second['file'], 'change' => second['change'],
                             'reason' => second['reason']}
                          ])
    hash = report_hash(report)
    assert_equal({'p1' => 'accepted'}, Dream::Owner.decide(c, hash, report, ['p1'], []))
    assert_equal({'p1' => 'accepted'}, Dream::Owner.states(load_config, hash))

    assert_equal({'p1' => 'accepted', second['id'] => 'rejected'},
                 Dream::Owner.decide(c, hash, report, [], [second['id']]))
    assert_equal({'p1' => 'accepted', second['id'] => 'rejected'}, Dream::Owner.states(c, hash))

    summary_path = @cfg['summary_file']
    assert_equal(SPEC['summary']['mode'].to_i(8), File.stat(summary_path).mode & 0o7777)
    document = Dream::Owner.read_summary(c)
    assert_equal(SPEC['summary']['fields'], document.keys)
    record = document['reports'][hash]
    assert_equal('accepted', record['proposals']['p1']['state'])
    assert_equal('rejected', record['proposals'][second['id']]['state'])
    raw = File.binread(summary_path)
    refute_includes(raw, report['proposals'][0]['change'])
    refute_includes(raw, report['proposals'][0]['reason'])
    refute_includes(raw, report['facts'][0]['exact_text'])

    refusal { Dream::Owner.decide(c, hash, report, [], []) }
    refusal { Dream::Owner.decide(c, hash, report, ['p1'], ['p1']) }
    refusal { Dream::Owner.decide(c, hash, report, ['p1', 'p1'], []) }
    refusal { Dream::Owner.decide(c, hash, report, ['missing'], []) }
    assert_equal({'p1' => 'accepted', second['id'] => 'rejected'}, Dream::Owner.states(c, hash))

    assert_equal({'p1' => 'rejected', second['id'] => 'accepted'},
                 Dream::Owner.decide(c, hash, report, [second['id']], ['p1']))
  end

  def test_apply_git_folder_commits_each_and_pushes_same_base
    repo, rev, remote = repo_with('AGENTS.md' => "old rule\n", 'RULES.md' => "old rules\n")
    branch = run_git(repo, 'symbolic-ref', '--short', 'HEAD').strip
    configure_target(repo)
    second = SPEC['second']
    report = multi_report(rev, [
                            {'id' => 'p1'},
                            {'id' => second['id'], 'file' => second['file'], 'change' => second['change'],
                             'reason' => second['reason']}
                          ])
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1', second['id']], [])
    result = Dream::Owner.apply(c, hash, report)

    assert_equal({'p1' => 'applied', second['id'] => 'applied'}, result)
    assert_equal(result, Dream::Owner.states(c, hash))
    assert_equal("Use short replies.\n", File.binread(File.join(repo, 'AGENTS.md')))
    assert_equal(second['change'], File.binread(File.join(repo, second['file'])))
    assert_equal('', run_git(repo, 'status', '--porcelain'))
    assert_equal(2, run_git(repo, 'rev-list', '--count', "#{rev}..HEAD").strip.to_i)
    assert_equal([SPEC['template']['file']], files_in_head(repo, 'HEAD~1'))
    assert_equal([second['file']], files_in_head(repo, 'HEAD'))
    assert_equal(run_git(repo, 'rev-parse', 'HEAD').strip,
                 run_git(remote, 'rev-parse', "refs/heads/#{branch}").strip)
  end

  def test_apply_forbidden_paths_are_refused_while_allowed_commit_applies
    repo, rev = repo_with('AGENTS.md' => "old rule\n", 'RULES.md' => "old rules\n")
    configure_target(repo)
    allowed = proposal('base_rev' => rev, 'id' => 'good', 'file' => SPEC['allowed_files'][1],
                       'change' => "clear rules\n")
    forbidden = SPEC['forbidden_paths'].each_with_index.map do |path, index|
      proposal('base_rev' => rev, 'id' => "bad-#{index + 1}", 'file' => path, 'change' => "unsafe\n")
    end
    report = fresh_report(rev)
    report['proposals'] = [allowed] + forbidden
    c = load_config
    hash = report_hash(report)
    ids = report['proposals'].map { |item| item['id'] }
    Dream::Owner.decide(c, hash, report, ids, [])
    error = refusal { Dream::Owner.apply(c, hash, report) }
    assert_includes(error.message, 'not allowed')
    states = Dream::Owner.states(c, hash)
    assert_equal('applied', states['good'])
    forbidden.each { |item| assert_equal('refused', states[item['id']]) }
    forbidden.each { |item| refute File.exist?(File.join(repo, item['file'])) }
    assert_equal(1, run_git(repo, 'rev-list', '--count', "#{rev}..HEAD").strip.to_i)
    assert_equal("clear rules\n", File.binread(File.join(repo, SPEC['allowed_files'][1])))
  end

  def test_apply_denies_two_same_base_proposals_for_one_file
    repo, rev = repo_with('AGENTS.md' => "old rule\n")
    configure_target(repo)
    report = multi_report(rev, [
                            {'id' => 'p1', 'change' => "first\n"},
                            {'id' => 'p2', 'change' => "second\n"}
                          ])
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1', 'p2'], [])
    refusal { Dream::Owner.apply(c, hash, report) }
    assert_equal({'p1' => 'applied', 'p2' => 'refused'}, Dream::Owner.states(c, hash))
    assert_equal("first\n", File.binread(File.join(repo, 'AGENTS.md')))
    assert_equal(1, run_git(repo, 'rev-list', '--count', "#{rev}..HEAD").strip.to_i)
  end

  def test_apply_refuses_when_head_is_not_proposal_base
    repo, rev = repo_with('AGENTS.md' => "old rule\n")
    configure_target(repo)
    report = fresh_report('b' * 40)
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1'], [])
    error = refusal { Dream::Owner.apply(c, hash, report) }
    assert_includes(error.message, 'base')
    assert_equal({'p1' => 'refused'}, Dream::Owner.states(c, hash))
    assert_equal(rev, run_git(repo, 'rev-parse', 'HEAD').strip)
    assert_equal("old rule\n", File.binread(File.join(repo, 'AGENTS.md')))
  end

  def test_apply_command_target_receives_exact_payload
    repo, rev = repo_with('AGENTS.md' => "old rule\n")
    capture = File.join(@dir, 'payload.json')
    script = File.join(@dir, 'apply.rb')
    File.write(script, "data = STDIN.read\nFile.binwrite(#{capture.inspect}, data)\n")
    configure('targets' => [target(repo).merge('apply_cmd' => [RbConfig.ruby, script])])
    report = fresh_report(rev)
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1'], [])
    assert_equal({'p1' => 'applied'}, Dream::Owner.apply(c, hash, report))
    payload = JSON.parse(File.binread(capture))
    assert_equal(SPEC['payload_keys'], payload.keys)
    proposal = report['proposals'][0]
    assert_equal(proposal['id'], payload['id'])
    assert_equal(proposal['target'], payload['target'])
    assert_equal(rev, payload['base_rev'])
    assert_equal(proposal['file'], payload['file'])
    assert_equal(proposal['change'], payload['change'])
    assert_equal(proposal['reason'], payload['reason'])
    assert_equal(rev, run_git(repo, 'rev-parse', 'HEAD').strip)
  end

  def test_apply_command_failure_records_refused
    repo, rev = repo_with('AGENTS.md' => "old rule\n")
    script = File.join(@dir, 'fail.rb')
    File.write(script, "exit 1\n")
    configure('targets' => [target(repo).merge('apply_cmd' => [RbConfig.ruby, script])])
    report = fresh_report(rev)
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1'], [])
    refusal(CODES['failed']) { Dream::Owner.apply(c, hash, report) }
    assert_equal({'p1' => 'refused'}, Dream::Owner.states(c, hash))
  end

  def test_apply_rechecks_review_and_refuses_unknown_target
    repo, rev = repo_with('AGENTS.md' => "old rule\n")
    configure_target(repo)
    report = fresh_report(rev)
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1'], [])
    tampered = JSON.parse(JSON.generate(report))
    tampered['proposals'][0]['file'] = '../escape'
    refusal(CODES['refused']) { Dream::Owner.apply(c, hash, tampered) }
    assert_equal({'p1' => 'accepted'}, Dream::Owner.states(c, hash))
    assert_equal(rev, run_git(repo, 'rev-parse', 'HEAD').strip)

    unknown = JSON.parse(JSON.generate(report))
    unknown['proposals'][0]['target'] = 'missing'
    unknown_hash = report_hash(unknown)
    Dream::Owner.decide(c, unknown_hash, unknown, ['p1'], [])
    refusal(CODES['refused']) { Dream::Owner.apply(c, unknown_hash, unknown) }
    assert_equal({'p1' => 'refused'}, Dream::Owner.states(c, unknown_hash))
  end

  def test_apply_push_failure_keeps_local_commit_and_records_refused
    repo, rev, remote = repo_with('AGENTS.md' => "old rule\n")
    branch = run_git(repo, 'symbolic-ref', '--short', 'HEAD').strip
    run_git(repo, 'push', '-q', 'origin', "refs/heads/#{branch}:refs/heads/#{branch}")
    hook = File.join(remote, 'hooks', 'pre-receive')
    File.binwrite(hook, "#!/bin/sh\nexit 1\n")
    File.chmod(0o755, hook)
    configure_target(repo)
    report = fresh_report(rev)
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1'], [])
    error = refusal(CODES['unreachable']) { Dream::Owner.apply(c, hash, report) }
    assert_equal({'p1' => 'refused'}, Dream::Owner.states(c, hash))
    head = run_git(repo, 'rev-parse', 'HEAD').strip
    refute_equal(rev, head)
    assert_includes(error.message, head)
    assert_equal("Use short replies.\n", File.binread(File.join(repo, 'AGENTS.md')))
    assert_equal('', run_git(repo, 'status', '--porcelain'))
    assert_equal(rev, run_git(remote, 'rev-parse', "refs/heads/#{branch}").strip)
    reason = Dream::Owner.read_summary(c)['reports'][hash]['proposals']['p1']['reason']
    assert_includes(reason, 'remains local')
  end

  def test_apply_refuses_missing_or_ambiguous_remote_before_commit
    repo, rev = repo_with({'AGENTS.md' => "old rule\n"}, 'target', false)
    configure_target(repo)
    report = fresh_report(rev)
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1'], [])
    error = refusal { Dream::Owner.apply(c, hash, report) }
    assert_includes(error.message, 'remote')
    assert_equal({'p1' => 'refused'}, Dream::Owner.states(c, hash))
    assert_equal(rev, run_git(repo, 'rev-parse', 'HEAD').strip)
    assert_equal("old rule\n", File.binread(File.join(repo, 'AGENTS.md')))

    run_git(repo, 'remote', 'add', 'one', File.join(@dir, 'one.git'))
    run_git(repo, 'remote', 'add', 'two', File.join(@dir, 'two.git'))
    other = JSON.parse(JSON.generate(report))
    other['date'] = '2026-12-27'
    other_hash = report_hash(other)
    Dream::Owner.decide(c, other_hash, other, ['p1'], [])
    refusal { Dream::Owner.apply(c, other_hash, other) }
    assert_equal({'p1' => 'refused'}, Dream::Owner.states(c, other_hash))
    assert_equal(rev, run_git(repo, 'rev-parse', 'HEAD').strip)
  end

  def test_apply_requires_full_base_revision
    repo, rev = repo_with('AGENTS.md' => "old rule\n")
    configure_target(repo)
    report = fresh_report(rev[0, 7])
    c = load_config
    hash = report_hash(report)
    refusal { Dream::Owner.decide(c, hash, report, ['p1'], []) }
    assert_equal({}, Dream::Owner.states(c, hash))
    refute File.exist?(@cfg['summary_file'])
    refusal { Dream::Owner.apply(c, hash, report) }
    assert_equal({}, Dream::Owner.states(c, hash))
    assert_equal(rev, run_git(repo, 'rev-parse', 'HEAD').strip)
  end

  def test_owner_config_must_be_owned_and_secure
    report = fresh_report('a' * 40)
    hash = report_hash(report)
    c = load_config
    link = File.join(@dir, 'link.yml')
    File.symlink(@config, link)
    refusal(CODES['unsafe']) { Dream::Owner.decide(c.merge('config_path' => link), hash, report, ['p1'], []) }
    refute File.exist?(@cfg['summary_file'])

    File.chmod(0o666, @config)
    refusal(CODES['unsafe']) { Dream::Owner.decide(load_config, hash, report, ['p1'], []) }
    refute File.exist?(@cfg['summary_file'])

    world = File.join(@dir, 'world')
    FileUtils.mkdir_p(world)
    File.chmod(0o777, world)
    bad_config = File.join(world, 'config.yml')
    File.write(bad_config, @cfg.to_yaml, perm: 0600)
    refusal(CODES['unsafe']) { Dream::Owner.decide(c.merge('config_path' => bad_config), hash, report, ['p1'], []) }
  end

  def test_summary_directory_and_file_must_be_protected
    second = SPEC['second']
    report = multi_report('a' * 40, [
                            {'id' => 'p1'},
                            {'id' => second['id'], 'file' => second['file'], 'change' => second['change'],
                             'reason' => second['reason']}
                          ])
    hash = report_hash(report)

    shared = File.join(@dir, 'shared')
    FileUtils.mkdir_p(shared)
    File.chmod(0o777, shared)
    configure('summary_file' => File.join(shared, 'dream.json'))
    c = load_config
    refusal(CODES['unsafe']) { Dream::Owner.decide(c, hash, report, ['p1'], []) }
    refute File.exist?(File.join(shared, 'dream.json'))

    missing = File.join(@dir, 'missing', 'dream.json')
    configure('summary_file' => missing)
    c = load_config
    refusal(CODES['settings']) { Dream::Owner.decide(c, hash, report, ['p1'], []) }
    refute Dir.exist?(File.dirname(missing))

    safe = File.join(@dir, 'published')
    FileUtils.mkdir_p(safe)
    File.chmod(0o755, safe)
    configure('summary_file' => File.join(safe, 'dream.json'))
    c = load_config
    assert_equal({'p1' => 'accepted'}, Dream::Owner.decide(c, hash, report, ['p1'], []))
    assert_equal({'p1' => 'accepted'}, Dream::Owner.states(c, hash))
    path = c['summary_file']
    assert_equal(0o644, File.stat(path).mode & 0o7777)
    File.chmod(0o600, path)
    refusal(CODES['unsafe']) { Dream::Owner.states(c, hash) }
    refusal(CODES['unsafe']) { Dream::Owner.decide(c, hash, report, [second['id']], []) }
    File.chmod(0o644, path)
    elsewhere = File.join(@dir, 'elsewhere.json')
    File.write(elsewhere, JSON.generate(Dream::Owner.read_summary(c)), perm: 0644)
    File.unlink(path)
    File.symlink(elsewhere, path)
    refusal(CODES['unsafe']) { Dream::Owner.states(c, hash) }
    refusal(CODES['unsafe']) { Dream::Owner.decide(c, hash, report, [second['id']], []) }
  end

  def test_apply_refuses_report_without_decisions_or_accepted_ids
    repo, rev = repo_with('AGENTS.md' => "old rule\n")
    configure_target(repo)
    report = fresh_report(rev)
    c = load_config
    hash = report_hash(report)
    refusal(CODES['refused']) { Dream::Owner.apply(c, hash, report) }
    Dream::Owner.decide(c, hash, report, [], ['p1'])
    refusal(CODES['refused']) { Dream::Owner.apply(c, hash, report) }
    assert_equal({'p1' => 'rejected'}, Dream::Owner.states(c, hash))
    assert_equal(rev, run_git(repo, 'rev-parse', 'HEAD').strip)
  end

  def test_apply_accepts_suffixed_report_date_round_trip
    repo, rev = repo_with('AGENTS.md' => "old rule\n")
    configure_target(repo)
    report = fresh_report(rev)
    c = load_config
    Dream::Reports.publish(c, report, '2026-12-26', nightly: true)
    second = Dream::Reports.publish(c, report, '2026-12-26', nightly: true)
    date = second['date']
    assert_match(/\A2026-12-26-\d{12}\z/, date)
    loaded, hash = Dream::Reports.read(c, second['report_hash'])
    assert_equal(date, loaded['date'])
    assert_equal({'p1' => 'accepted'}, Dream::Owner.decide(c, hash, loaded, ['p1'], []))
    assert_equal({'p1' => 'applied'}, Dream::Owner.apply(c, hash, loaded))
    record = Dream::Owner.read_summary(c)['reports'][hash]
    assert_equal(date, record['date'])
    assert_equal({'p1' => 'applied'}, Dream::Owner.states(c, hash))
    assert_equal("Use short replies.\n", File.binread(File.join(repo, 'AGENTS.md')))
  end

  def test_partial_apply_keeps_report_base_for_later_run
    repo, rev, remote = repo_with('AGENTS.md' => "old rule\n", 'RULES.md' => "old rules\n")
    branch = run_git(repo, 'symbolic-ref', '--short', 'HEAD').strip
    configure_target(repo)
    second = SPEC['second']
    report = multi_report(rev, [
                            {'id' => 'p1'},
                            {'id' => second['id'], 'file' => second['file'], 'change' => second['change'],
                             'reason' => second['reason']}
                          ])
    c = load_config
    hash = report_hash(report)
    assert_equal({'p1' => 'accepted'}, Dream::Owner.decide(c, hash, report, ['p1'], []))
    assert_equal({'p1' => 'applied'}, Dream::Owner.apply(c, hash, report))
    first_head = run_git(repo, 'rev-parse', 'HEAD').strip
    assert_equal(rev, run_git(repo, 'rev-parse', "#{first_head}^").strip)

    assert_equal({'p1' => 'applied', second['id'] => 'accepted'},
                 Dream::Owner.decide(c, hash, report, [second['id']], []))
    assert_equal({'p1' => 'applied', second['id'] => 'applied'}, Dream::Owner.apply(c, hash, report))
    assert_equal(second['change'], File.binread(File.join(repo, second['file'])))
    assert_equal('', run_git(repo, 'status', '--porcelain'))
    assert_equal(2, run_git(repo, 'rev-list', '--count', "#{rev}..HEAD").strip.to_i)
    assert_equal([SPEC['template']['file']], files_in_head(repo, 'HEAD~1'))
    assert_equal([second['file']], files_in_head(repo, 'HEAD'))
    assert_equal(run_git(repo, 'rev-parse', 'HEAD').strip,
                 run_git(remote, 'rev-parse', "refs/heads/#{branch}").strip)
  end

  def test_separate_apply_refuses_unrecorded_intermediate_commit
    repo, rev = repo_with('AGENTS.md' => "old rule\n", 'RULES.md' => "old rules\n")
    configure_target(repo)
    second = SPEC['second']
    report = multi_report(rev, [
                            {'id' => 'p1'},
                            {'id' => second['id'], 'file' => second['file'], 'change' => second['change'],
                             'reason' => second['reason']}
                          ])
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1'], [])
    Dream::Owner.apply(c, hash, report)
    File.binwrite(File.join(repo, 'WATCHDOG.md'), "outside\n")
    run_git(repo, 'add', 'WATCHDOG.md')
    run_git(repo, '-c', 'user.name=Test', '-c', 'user.email=test', 'commit', '-q', '-m', 'outside')
    outside = run_git(repo, 'rev-parse', 'HEAD').strip
    Dream::Owner.decide(c, hash, report, [second['id']], [])
    error = refusal { Dream::Owner.apply(c, hash, report) }
    assert_includes(error.message, 'history')
    assert_equal({'p1' => 'applied', second['id'] => 'refused'}, Dream::Owner.states(c, hash))
    assert_equal(outside, run_git(repo, 'rev-parse', 'HEAD').strip)
    assert_equal("old rules\n", File.binread(File.join(repo, 'RULES.md')))
  end

  def test_separate_apply_refuses_intermediate_commit_from_another_target
    repo, rev = repo_with('AGENTS.md' => "old rule\n", 'RULES.md' => "old rules\n")
    configure('targets' => [target(repo), target(repo).merge('name' => 'other')])
    second = SPEC['second']
    report = multi_report(rev, [
                            {'id' => 'p1'},
                            {'id' => second['id'], 'target' => 'other', 'file' => second['file'],
                             'change' => second['change'], 'reason' => second['reason']}
                          ])
    c = load_config
    hash = report_hash(report)
    Dream::Owner.decide(c, hash, report, ['p1'], [])
    Dream::Owner.apply(c, hash, report)
    Dream::Owner.decide(c, hash, report, [second['id']], [])
    refusal { Dream::Owner.apply(c, hash, report) }
    assert_equal({'p1' => 'applied', second['id'] => 'refused'}, Dream::Owner.states(c, hash))
    assert_equal("old rules\n", File.binread(File.join(repo, 'RULES.md')))
  end

  def test_cli_decide_and_proposals_share_published_states
    repo, rev = repo_with('AGENTS.md' => "old rule\n")
    configure_target(repo)
    second = SPEC['second']
    report = multi_report(rev, [
                            {'id' => 'p1'},
                            {'id' => second['id'], 'file' => second['file'], 'change' => second['change'],
                             'reason' => second['reason']}
                          ])
    published = Dream::Reports.publish(load_config, report, report['date'])
    hash = published['report_hash']
    out = cli('decide', hash, '--accept', 'p1', '--reject', second['id'], '--json')
    result = JSON.parse(out)
    assert_equal(1, result['format'])
    assert_equal(hash, result['report_hash'])
    assert_equal({'p1' => 'accepted', second['id'] => 'rejected'}, result['states'])
    rows = JSON.parse(cli('proposals', 'newest', '--json'))
    assert_equal(['accepted', 'rejected'], rows.map { |row| row['state'] })
    assert rows.all? { |row| row['report_hash'] == hash }
  end
end
