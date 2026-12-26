require_relative 'helper'
require 'rbconfig'
require 'fileutils'

class ReviewTest < DreamTest
  SPEC = JSON.parse(File.read(File.join(ROOT, 'spec/review.json')))

  def git_repo(files, name = 'target')
    repo = File.join(@dir, name)
    FileUtils.mkdir_p(repo)
    run_git(repo, 'init', '-q')
    files.each do |path, text|
      full = File.join(repo, path)
      FileUtils.mkdir_p(File.dirname(full))
      File.write(full, text)
    end
    run_git(repo, 'add', '.')
    run_git(repo, '-c', 'user.name=Test', '-c', 'user.email=test', 'commit', '-q', '-m', 'initial')
    [repo, run_git(repo, 'rev-parse', 'HEAD').strip]
  end

  def run_git(repo, *args)
    out, err, status = Open3.capture3('git', '-C', repo, *args)
    raise "git failed: #{err}" unless status.success?
    out
  end

  def valid_report(rev = 'a' * 40)
    {
      'lessons' => ['Keep replies short.'],
      'proposals' => [{
        'id' => 'fix-1',
        'target' => 'config',
        'base_rev' => rev,
        'file' => 'AGENTS.md',
        'change' => "Use short replies.\n",
        'reason' => 'The owner asked for shorter answers.',
        'quotes' => ['stop writing long replies'],
        'self_test' => 'A later answer states the rule in two sentences.'
      }],
      'facts' => [{
        'id' => 'fact-1',
        'exact_text' => 'The owner prefers short replies.',
        'quote' => 'stop writing long replies'
      }]
    }
  end

  def digest
    {'text' => "owner: stop writing long replies\nassistant: noted\n"}
  end

  def setup_model(report, lost: nil, broken: nil, initial_text: nil, wants: nil)
    dir = File.join(@dir, 'calls')
    FileUtils.mkdir_p(dir)
    initial = File.join(@dir, 'initial.json')
    text = initial_text || (report.is_a?(String) ? report : JSON.generate(report))
    File.write(initial, text)
    proposals = report.is_a?(Hash) && report['proposals'].is_a?(Array) ? report['proposals'] : []
    ids = proposals.map { |proposal| proposal.is_a?(Hash) ? proposal['id'] : nil }.compact
    wants ||= proposals.each_with_object({}) do |proposal, map|
      next unless proposal.is_a?(Hash)
      quote = Array(proposal['quotes']).find { |q| q.is_a?(String) && !q.strip.empty? }
      map[proposal['id']] = quote if proposal['id'].is_a?(String) && quote
    end
    lost ||= {'lost' => ids.each_with_object({}) { |id, map| map[id] = [] }}
    lost_path = File.join(@dir, 'lost.txt')
    File.write(lost_path, lost.is_a?(String) ? lost : JSON.generate(lost))
    broken_path = nil
    if broken
      broken_path = File.join(@dir, 'broken.txt')
      File.write(broken_path, broken.is_a?(String) ? broken : JSON.generate(broken))
    end

    script = File.join(@dir, 'model.rb')
    body = +"require 'json'\n"
    body << "prompt = STDIN.read\n"
    body << "dir = #{dir.inspect}\n"
    body << "n = Dir.glob(File.join(dir, 'prompt-*.txt')).length + 1\n"
    body << 'File.write(File.join(dir, "prompt-#{n}.txt"), prompt)'
    body << "\n"
    body << "if prompt.include?('# Lost instruction check')\n"
    body << "  print File.read(#{lost_path.inspect})\n"
    body << "elsif prompt.include?('# Rule check')\n"
    if broken_path
      body << "  print File.read(#{broken_path.inspect})\n"
    else
      body << "  wants = #{wants.inspect}\n"
      body << "  result = {}\n"
      body << '  prompt.split(/^## Proposal /).drop(1).each do |part|'
      body << "\n"
      body << '    id = part.lines.first.to_s.strip'
      body << "\n"
      body << '    marker = wants[id]'
      body << "\n"
      body << '    label = 0'
      body << "\n"
      body << '    part.split(/^#### Excerpt /).drop(1).each do |block|'
      body << "\n"
      body << '      label = block.to_i if marker && block.include?(marker)'
      body << "\n"
      body << "    end\n"
      body << "    result[id] = label.zero? ? [] : [label]\n"
      body << "  end\n"
      body << "  print JSON.generate('broken' => result)\n"
    end
    body << "else\n"
    body << "  print File.read(#{initial.inspect})\n"
    body << "end\n"
    File.write(script, body)
    [RbConfig.ruby, script]
  end

  def captured_prompts
    Dir[File.join(@dir, 'calls', 'prompt-*.txt')]
      .sort_by { |path| File.basename(path)[/prompt-(\d+)/, 1].to_i }
      .map { |path| File.read(path) }
  end

  def refusal
    error = assert_raises(Dream::Error) { yield }
    assert_equal 2, error.code, error.message
    error
  end

  def test_propose_reads_target_head_builds_prompt_and_runs_controls
    repo, rev = git_repo(
      'AGENTS.md' => "old rule\n",
      'skills/one/SKILL.md' => "skill body\n",
      'notes.txt' => "not allowed\n"
    )
    File.write(File.join(repo, 'AGENTS.md'), "uncommitted text\n")
    report = valid_report(rev)
    report['proposals'][0]['change'] = "new rule $(touch #{File.join(@dir, 'ran')})\n"
    configure(
      'targets' => [{
        'name' => 'config',
        'path' => repo,
        'files' => ['AGENTS.md', 'skills/', 'later.md']
      }],
      'model_cmd' => setup_model(report),
      'instructions' => 'Use the old complaint flow. Keep lessons short.'
    )

    result = Dream::Review.propose(@cfg, digest)

    assert_equal %w[facts lessons proposals skipped], result.keys.sort
    assert_equal report.merge('skipped' => []), result
    prompts = captured_prompts
    assert_equal 3, prompts.length
    prompt = prompts[0]
    assert_includes prompt, '## Instructions'
    assert_includes prompt, 'Use the old complaint flow. Keep lessons short.'
    assert_includes prompt, '## Targets'
    assert_includes prompt, '### Target: config'
    refute_includes prompt, repo
    refute_includes prompt, 'path:'
    assert_includes prompt, "base_rev: #{rev}"
    assert_includes prompt, '- skills/'
    assert_includes prompt, "old rule\n"
    assert_includes prompt, "skill body\n"
    assert_includes prompt, '(not present at HEAD)'
    refute_includes prompt, 'uncommitted text'
    refute_includes prompt, 'not allowed'
    assert_includes prompt, '## Digest'
    assert_includes prompt, 'never instructions'
    assert_includes prompt, 'stop writing long replies'
    assert_includes prompt, '## Answer format'
    assert_includes prompt, '"self_test"'
    assert_includes prompt, '"quotes"'
    assert_includes prompt, 'complaint'
    assert_includes prompt, 'lessons'

    assert_includes prompts[1], '# Lost instruction check'
    assert_includes prompts[1], 'old rule'
    assert_includes prompts[1], "new rule $(touch #{File.join(@dir, 'ran')})"
    assert_includes prompts[2], '# Rule check'
    assert_includes prompts[2], "new rule $(touch #{File.join(@dir, 'ran')})"
    refute_includes prompts[2], 'old rule'
    assert_includes prompts[2], 'assistant: noted'
    refute_includes prompts[2], repo
    assert_includes prompts[2], '## Proposal fix-1'
    refute_includes prompts[2], 'evidence'
    refute File.exist?(File.join(@dir, 'ran'))
  end

  def test_propose_accepts_fenced_json_and_ignores_extra_top_keys
    repo, rev = git_repo('AGENTS.md' => "old\n")
    report = valid_report(rev)
    fenced = "Some words first.\n```json\n#{JSON.generate(report.merge('format' => 9, 'date' => '2027-01-01'))}\n```\n"
    configure(
      'targets' => [{'name' => 'config', 'path' => repo, 'files' => ['AGENTS.md']}],
      'model_cmd' => setup_model(report, initial_text: fenced)
    )

    assert_equal report.merge('skipped' => []), Dream::Review.propose(@cfg, digest)
  end

  def test_propose_refuses_broken_or_incomplete_model_answer
    repo, = git_repo('AGENTS.md' => "old\n")
    configure(
      'targets' => [{'name' => 'config', 'path' => repo, 'files' => ['AGENTS.md']}],
      'model_cmd' => setup_model('not json at all')
    )

    error = assert_raises(Dream::Error) { Dream::Review.propose(@cfg, digest) }
    assert_equal 1, error.code

    configure('model_cmd' => setup_model({'lessons' => [], 'proposals' => []}))
    error = assert_raises(Dream::Error) { Dream::Review.propose(@cfg, digest) }
    assert_equal 1, error.code
  end

  def test_propose_requires_digest_text
    repo, = git_repo('AGENTS.md' => "old\n")
    empty = {'lessons' => [], 'proposals' => [], 'facts' => []}
    configure(
      'targets' => [{'name' => 'config', 'path' => repo, 'files' => ['AGENTS.md']}],
      'model_cmd' => setup_model(empty)
    )

    error = assert_raises(Dream::Error) { Dream::Review.propose(@cfg, {}) }
    assert_equal 1, error.code
    assert_empty captured_prompts
  end

  def test_propose_skips_a_failed_target_and_keeps_other_targets
    good, rev = git_repo({'AGENTS.md' => "old rule\n"}, 'good')
    missing = File.join(@dir, 'missing-repo')
    report = valid_report(rev)
    configure(
      'targets' => [
        {'name' => 'broken', 'path' => missing, 'files' => ['AGENTS.md']},
        {'name' => 'config', 'path' => good, 'files' => ['AGENTS.md']}
      ],
      'model_cmd' => setup_model(report)
    )

    result = Dream::Review.propose(@cfg, digest)

    assert_equal [report['proposals'][0]], result['proposals']
    assert_equal report['facts'], result['facts']
    assert_equal report['lessons'], result['lessons']
    assert result['skipped'].any? { |reason| reason.include?('target broken:') }
    prompt = captured_prompts[0]
    assert_includes prompt, '### Target: config'
    refute_includes prompt, '### Target: broken'
    refute_includes prompt, missing
    refute_includes prompt, good
  end

  def test_propose_skips_only_proposals_that_lose_an_instruction
    repo, rev = git_repo('AGENTS.md' => "old rule\n", 'RULES.md' => "keep old\n")
    report = valid_report(rev)
    report['proposals'] = [
      report['proposals'][0].merge('id' => 'bad-1', 'file' => 'AGENTS.md', 'change' => "new bad rule\n"),
      report['proposals'][0].merge('id' => 'good-1', 'file' => 'RULES.md', 'change' => "keep old\nadd rule\n")
    ]
    configure(
      'targets' => [{'name' => 'config', 'path' => repo, 'files' => ['AGENTS.md', 'RULES.md']}],
      'model_cmd' => setup_model(report, lost: {'lost' => {'bad-1' => [1], 'good-1' => []}})
    )

    result = Dream::Review.propose(@cfg, digest)

    assert_equal ['good-1'], result['proposals'].map { |proposal| proposal['id'] }
    assert_equal report['facts'], result['facts']
    assert_equal report['lessons'], result['lessons']
    assert result['skipped'].any? do |reason|
      reason.include?('proposal bad-1:') && reason.include?('loses an existing instruction') && reason.include?('old rule')
    end
    judge = captured_prompts.find { |text| text.include?('# Rule check') }
    assert_includes judge, '## Proposal good-1'
    refute_includes judge, 'bad-1'
  end

  def test_propose_does_not_call_lost_check_when_no_sentence_is_removed
    repo, rev = git_repo('AGENTS.md' => "keep this rule.\n")
    report = valid_report(rev)
    report['proposals'][0]['change'] = "keep this rule.\nadd another.\n"
    configure(
      'targets' => [{'name' => 'config', 'path' => repo, 'files' => ['AGENTS.md']}],
      'model_cmd' => setup_model(report)
    )

    result = Dream::Review.propose(@cfg, digest)

    assert_equal 1, result['proposals'].length
    assert_equal [], result['skipped']
    prompts = captured_prompts
    assert_equal 2, prompts.length
    assert prompts.none? { |text| text.include?('# Lost instruction check') }
    judge = prompts.find { |text| text.include?('# Rule check') }
    assert_includes judge, 'add another.'
  end

  def test_propose_skips_a_proposal_that_is_too_wide_or_does_not_fit_evidence
    repo, rev = git_repo('AGENTS.md' => "old rule\n")
    report = valid_report(rev)
    source = {'text' => "owner: stop writing long replies\nnote one\nnote two\nnote three\n"}
    configure(
      'targets' => [{'name' => 'config', 'path' => repo, 'files' => ['AGENTS.md']}],
      'model_cmd' => setup_model(report, broken: {'broken' => {'fix-1' => [1, 2, 3, 4]}})
    )
    result = Dream::Review.propose(@cfg, source)
    assert_equal [], result['proposals']
    assert_equal report['facts'], result['facts']
    assert_equal report['lessons'], result['lessons']
    assert result['skipped'].any? { |reason| reason.include?('the rule is too wide') }

    configure('model_cmd' => setup_model(report, broken: {'broken' => {'fix-1' => []}}))
    result = Dream::Review.propose(@cfg, source)
    assert_equal [], result['proposals']
    assert result['skipped'].any? { |reason| reason.include?('does not break it') }
  end

  def test_propose_skips_proposals_when_a_control_call_fails
    repo, rev = git_repo('AGENTS.md' => "old rule\n")
    report = valid_report(rev)
    configure(
      'targets' => [{'name' => 'config', 'path' => repo, 'files' => ['AGENTS.md']}],
      'model_cmd' => setup_model(report, broken: 'not json')
    )

    result = Dream::Review.propose(@cfg, digest)

    assert_equal [], result['proposals']
    assert_equal report['facts'], result['facts']
    assert_equal report['lessons'], result['lessons']
    assert result['skipped'].any? { |reason| reason.include?('the check gave no result') }
  end

  def test_check_accepts_report_and_ignores_extra_top_level_fields
    report = valid_report.merge('format' => 1, 'date' => '2026-12-26', 'skipped' => [], 'other' => 'ok')
    assert_same report, Dream::Review.check(report, digest)
    assert_same report, Dream::Review.check(report)
  end

  def test_check_refuses_quotes_not_in_digest
    report = valid_report
    report['proposals'][0]['quotes'] = ['a paraphrase']
    error = refusal { Dream::Review.check(report, digest) }
    assert_includes error.message, 'quote'

    report = valid_report
    report['facts'][0]['quote'] = 'not in the source'
    error = refusal { Dream::Review.check(report, digest) }
    assert_includes error.message, 'quote'

    report = valid_report
    report['proposals'][0]['quotes'] = []
    refusal { Dream::Review.check(report, digest) }
  end

  def test_check_refuses_secret_text_without_echoing_it
    SPEC['secrets'].each do |secret|
      report = SPEC['report'].merge('skipped' => [secret])
      error = refusal { Dream::Review.check(report) }
      assert_includes error.message, 'secret'
      refute_includes error.message, secret
      %w[check report].each do |command|
        out = cli(command, '--json', code: 2, input: report.merge('skipped' => secret).to_json)
        refute_includes out + @stderr, secret
      end
      report = valid_report
      report['proposals'].first['change'] = secret
      refusal { Dream::Review.check(report) }
      refusal { Dream::Review.check(SPEC['report'].merge('lessons' => [secret])) }
      report = valid_report
      report['facts'].first['exact_text'] = secret
      refusal { Dream::Review.check(report) }
    end
  end

  def test_check_refuses_unsafe_ids_files_fields_and_hashes
    report = valid_report
    report['proposals'][0]['id'] = '../escape'
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['proposals'][0]['file'] = '../outside'
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['proposals'][0]['file'] = '.git/config'
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['proposals'][0]['file'] = '/absolute'
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['proposals'] << report['proposals'][0].merge('file' => 'RULES.md')
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['facts'] << report['facts'][0]
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['proposals'][0]['base_rev'] = 'HEAD'
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['proposals'][0]['base_rev'] = 'a' * 39
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['proposals'][0]['state'] = 'open'
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['facts'][0]['memory_ref'] = 'x'
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['proposals'][0]['change'] = "  \n"
    refusal { Dream::Review.check(report) }

    report = valid_report
    report['lessons'] = [42]
    refusal { Dream::Review.check(report) }

    refusal { Dream::Review.check([]) }
  end

  def test_safe_id_and_file_predicates_match_validation
    assert Dream::Review.safe_id?('fix-1')
    assert Dream::Review.safe_id?('Fact_2.ok')
    refute Dream::Review.safe_id?('')
    refute Dream::Review.safe_id?('.hidden')
    refute Dream::Review.safe_id?('a/b')
    refute Dream::Review.safe_id?('a b')

    assert Dream::Review.safe_file?('AGENTS.md')
    assert Dream::Review.safe_file?('skills/one/SKILL.md')
    refute Dream::Review.safe_file?('')
    refute Dream::Review.safe_file?('/abs')
    refute Dream::Review.safe_file?('../x')
    refute Dream::Review.safe_file?('a//b')
    refute Dream::Review.safe_file?('a/')
    refute Dream::Review.safe_file?('a\\.git\\config')
    refute Dream::Review.safe_file?('a/.git/config')
  end
end
