require 'minitest/autorun'
require 'tmpdir'
require 'rbconfig'
require_relative '../lib/dream'

ENV['GIT_CONFIG_GLOBAL'] = File::NULL
ENV['GIT_CONFIG_NOSYSTEM'] = '1'
ENV['GIT_ALLOW_PROTOCOL'] = 'file'
%w[AUTHOR COMMITTER].each do |role|
  ENV["GIT_#{role}_NAME"] = 'Example'
  ENV["GIT_#{role}_EMAIL"] = 'example'
end

class DreamTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  def setup
    @dir = Dir.mktmpdir('dream')
    @config = File.join(@dir, 'config.yml')
    @cfg = {'data_dir' => File.join(@dir, 'data'), 'sessions_dir' => File.join(@dir, 'sessions'),
            'report_dir' => File.join(@dir, 'reports'), 'summary_file' => File.join(@dir, 'dream.json'),
            'model_cmd' => [RbConfig.ruby, File.join(ROOT, 'example/model.rb')]}
    FileUtils.mkdir_p(@cfg['sessions_dir'])
    configure({})
  end

  def teardown
    FileUtils.remove_entry_secure(@dir)
  end

  def configure(hash)
    @cfg.merge!(hash)
    File.write(@config, @cfg.to_yaml, perm: 0600)
    @cfg
  end

  def cli(*args, input: '', code: 0)
    out, @stderr, status = Open3.capture3({'HOME' => @dir}, File.join(ROOT, 'dream'), *args,
                                         '--config', @config, stdin_data: input)
    assert_equal code, status.exitstatus, "#{args.inspect}: #{@stderr} #{out}"
    out
  end
end
