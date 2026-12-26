require 'find'

class Privacy
  attr_reader :clean

  def initialize
    @patterns = [%r{/(?:Users|home)/(?!Shared/)[^/\s]+/}, /\b(?:\d{1,3}\.){3}\d{1,3}\b/,
                 /\b(?:[a-f0-9]{2}:){5}[a-f0-9]{2}\b/i, /[\w.+-]+@[\w-]+(?:\.[\w-]+)*/]
    @clean = true
  end

  def check(path, text)
    text.each_line.with_index(1) do |line, number|
      line = line.sub(%r{\A\s*- uses: actions/checkout@[0-9a-f]{40}\s*\z}, '')
      next unless @patterns.any? { |pattern| pattern.match?(line) }
      warn "#{path}:#{number}"
      @clean = false
    end
  end
end

if __FILE__ == $PROGRAM_NAME
  scan = Privacy.new
  Find.find('.') do |path|
    Find.prune if %w[./.git ./example/output ./dist].include?(path)
    scan.check(path, File.read(path)) if File.file?(path)
  end
  exit scan.clean
end
