module Dream
  module Signals
    module Status
      module_function

      def build(_c, report, hash, states, facts, failure)
        proposals = report ? report['proposals'] : []
        date = report ? Text.clean(report['date'], 40) : ''
        date = 'none' if date.empty?
        open = proposals.count { |proposal| states.fetch(proposal['id'], 'open') == 'open' }
        applied = proposals.count { |proposal| states[proposal['id']] == 'applied' }
        refused = proposals.count { |proposal| states[proposal['id']] == 'refused' }
        saved = facts.count { |fact| fact['memory_state'] == 'saved' }
        failed = facts.count { |fact| fact['memory_state'] == 'failed' }
        key = report ? Text.clean(hash, 120) : ''
        key = date if key.empty?
        since = report && date != 'none' ? "#{date[0, 10]}T00:00:00Z" : ''
        messages = []
        if report && open.positive?
          messages << {
            'id' => "open:#{key}",
            'text' => "#{open} open proposal#{'s' unless open == 1} in the report of #{date}",
            'do' => 'run: dream proposals newest --config FILE',
            'since' => since
          }
        end
        if report && failed.positive?
          messages << {
            'id' => "facts-failed:#{key}",
            'text' => "#{failed} fact#{'s' unless failed == 1} failed to save from the report of #{date}",
            'do' => "run: dream facts #{date} --config FILE",
            'since' => since
          }
        end
        failure_entry = failure_message(failure)
        messages << failure_entry if failure_entry
        {
          'format' => 1,
          'program' => 'dream',
          'state' => messages.empty? ? 'ok' : 'attention',
          'facts' => [
            {'name' => 'newest report', 'text' => date},
            {'name' => 'open proposals', 'text' => open.to_s},
            {'name' => 'applied proposals', 'text' => applied.to_s},
            {'name' => 'refused proposals', 'text' => refused.to_s},
            {'name' => 'facts saved', 'text' => saved.to_s},
            {'name' => 'facts failed', 'text' => failed.to_s},
            {'name' => 'last failure', 'text' => failure ? failure_text(failure) : 'none'}
          ],
          'messages' => messages
        }
      end

      def failure_message(failure)
        return nil unless failure

        time = Text.clean(failure['time'], 80)
        code = failure['code']
        detail = Text.clean(failure['text'])
        text = "the last dream run failed (code #{code})"
        text = "#{text}: #{detail}" unless detail.empty?
        {
          'id' => 'run-failed',
          'text' => text,
          'do' => 'run: dream log --last 20 --config FILE',
          'since' => time.empty? ? Dream.now : time
        }
      end

      def failure_text(failure)
        time = Text.clean(failure['time'], 80)
        code = failure['code']
        detail = Text.clean(failure['text'])
        text = time.empty? ? "code #{code}" : "#{time} code #{code}"
        detail.empty? ? text : "#{text}: #{detail}"
      end
    end
  end
end
