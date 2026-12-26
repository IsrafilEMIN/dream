require 'json'
require 'yaml'
require 'time'
require 'date'
require 'digest'
require 'fileutils'
require 'open3'
require 'timeout'
require 'securerandom'

module Dream
  SPEC = JSON.parse(File.read(File.join(__dir__, '../spec/contract.json')))
  EXITS = File.read(File.join(__dir__, '../spec/exit-codes')).lines.to_h do |line|
    code, rest = line.chomp.split(' ', 2)
    [code.to_i, rest.split(' | ')]
  end

  class Error < StandardError
    attr_reader :code
    def initialize(code, detail)
      @code = code
      super(detail)
    end
  end

  module_function

  def now
    Time.now.utc.iso8601(6)
  end

  def atomic(path, string, mode: 0600)
    FileUtils.mkdir_p(File.dirname(path), mode: 0700)
    temp = "#{path}.#{SecureRandom.hex(12)}"
    File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0600) do |file|
      file.write(string)
      file.flush
      file.chmod(mode) unless mode == 0600
      file.fsync
    end
    File.rename(temp, path)
  ensure
    File.unlink(temp) if temp && File.exist?(temp)
  end

  def lock(path)
    FileUtils.mkdir_p(File.dirname(path), mode: 0700)
    File.open(path, File::RDWR | File::CREAT | File::NOFOLLOW, 0600) do |file|
      raise Error.new(75, 'lock held') unless file.flock(File::LOCK_EX | File::LOCK_NB)
      yield
    end
  end

  def command(argv, input, timeout, step: nil)
    feed = status = nil
    env = {'DREAM_MODEL_STEP' => step}
    writer, reader, child = Open3.popen2(env, [argv.first, argv.first], *argv.drop(1), pgroup: true, err: File::NULL)
    Timeout.timeout(timeout) do
      feed = Thread.new do
        begin
          writer.write(input)
        rescue Errno::EPIPE
        ensure
          writer.close
        end
      end
      output = reader.read
      feed.value
      status = child.value
      unless status.success?
        code = status.exitstatus
        raise Error.new([69, 124].include?(code) ? code : 1, 'configured command failed')
      end
      output
    end
  rescue Timeout::Error
    raise Error.new(124, 'configured command exceeded its time limit')
  rescue Errno::ENOENT, Errno::EACCES
    raise Error.new(78, 'configured command is not executable')
  ensure
    if child && !status
      begin
        Process.kill('KILL', -child.pid)
      rescue Errno::ESRCH
      end
      child.join
    end
    feed.join if feed
    reader.close if reader
  end
end

require_relative 'settings/main'
require_relative 'sources/main'
require_relative 'review/main'
require_relative 'owner/main'
require_relative 'signals/main'
require_relative 'reports/main'
require_relative 'night/main'
