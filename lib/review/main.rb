require_relative 'secrets'
require_relative 'targets'
require_relative 'prompt'
require_relative 'check'
require_relative 'controls'

module Dream
  module Review
    module_function

    def propose(c, digest)
      targets, skipped = Targets.read(c)
      prompt = Prompt.build(c, digest, targets)
      answer = Dream.command(c['model_cmd'], prompt, c['timeout'], step: 'review')
      report = Prompt.parse_answer(answer)
      Controls.run(c, digest, targets, report, skipped)
      report['skipped'] = skipped
      report
    end

    def check(report, digest = nil)
      Check.run(report, digest)
    end

    def safe_id?(id)
      Check.safe_id?(id)
    end

    def safe_file?(path)
      Check.safe_file?(path)
    end
  end
end
