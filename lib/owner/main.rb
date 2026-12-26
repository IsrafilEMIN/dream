require_relative '../review/main'
require_relative '../reports/main'
require_relative 'storage'
require_relative 'targets'

module Dream
  module Owner
    module_function

    def fail2!(detail)
      raise Dream::Error.new(2, detail)
    end

    def config!(path)
      Storage.config!(path)
    end

    def read_summary(c)
      path = Storage.summary_path(c)
      Storage.load_document(path, false)
    end

    def states(c, hash)
      return {} if hash.nil?
      document = read_summary(c)
      record = document['reports'][hash]
      return {} unless record
      state_map(record)
    end

    def decide(c, hash, report, accept_ids, reject_ids)
      Storage.config!(c.is_a?(Hash) ? c['config_path'] : nil)
      hash_key!(hash)
      Dream::Review.check(report)
      by_id = proposals_by_id!(report)
      accept = id_list!(accept_ids)
      reject = id_list!(reject_ids)
      fail2!('no decisions given') if accept.empty? && reject.empty?
      (accept & reject).each { |id| fail2!("proposal #{id} cannot be accepted and rejected") }
      (accept + reject).group_by { |id| id }.each do |id, list|
        fail2!("proposal #{id} is listed more than once") if list.length > 1
      end
      (accept + reject).each do |id|
        fail2!("unknown proposal #{id}") unless by_id.key?(id)
      end
      date = report_date(report)
      Storage.mutate(c) do |document, save|
        record = document['reports'][hash]
        unless record
          record = {'proposals' => {}}
          document['reports'][hash] = record
        end
        record['date'] = date
        accept.each { |id| set_decision!(record, id, 'accepted') }
        reject.each { |id| set_decision!(record, id, 'rejected') }
        record['decided_at'] = Dream.now
        save.call
        state_map(record)
      end
    end

    def apply(c, hash, report)
      Storage.config!(c.is_a?(Hash) ? c['config_path'] : nil)
      hash_key!(hash)
      Dream::Review.check(report)
      by_id = proposals_by_id!(report)
      date = report_date(report)
      cache = {}
      first_error = nil
      result = Storage.mutate(c) do |document, save|
        record = document['reports'][hash]
        fail2!('the report has no owner decision') unless record
        decisions = record['proposals']
        decisions.each do |id, item|
          next unless item['state'] == 'accepted'
          fail2!("report does not contain accepted proposal #{id}") unless by_id.key?(id)
        end
        accepted = report['proposals'].map { |proposal| proposal['id'] }.select do |id|
          item = decisions[id]
          item && item['state'] == 'accepted'
        end
        fail2!('the report has no accepted proposals') if accepted.empty?
        report = report.merge('date' => date)
        accepted.each do |id|
          proposal = by_id[id]
          outcome = nil
          error = nil
          begin
            outcome = Targets.apply_proposal(c, report, proposal, cache, record)
          rescue Dream::Error => caught
            error = caught
          rescue SystemCallError
            error = Dream::Error.new(1, 'target file operation failed')
          end
          item = decisions[id]
          if error
            reason = error.message.to_s[0, 300]
            decisions[id] = item.merge('state' => 'refused', 'reason' => reason, 'updated_at' => Dream.now)
            first_error ||= error
          else
            updated = item.merge('state' => 'applied', 'updated_at' => Dream.now)
            updated['commit'] = outcome['commit'] if outcome && outcome['commit']
            updated.delete('reason')
            decisions[id] = updated
            record['applied_at'] = Dream.now
          end
          record['proposals'] = decisions
          save.call
        end
        state_map(record)
      end
      raise first_error if first_error
      result
    end

    def state_map(record)
      record['proposals'].each_with_object({}) do |(id, item), out|
        out[id] = item['state']
      end
    end

    def set_decision!(record, id, state)
      item = record['proposals'][id]
      if item && %w[applied refused].include?(item['state'])
        fail2!("proposal #{id} was already #{item['state']}")
      end
      return if item && item['state'] == state
      record['proposals'][id] = {'state' => state, 'updated_at' => Dream.now}
    end

    def hash_key!(hash)
      unless hash.is_a?(String) && !hash.empty? && hash.bytesize <= 200 && !hash.match?(/[[:cntrl:]]/)
        fail2!('invalid report hash')
      end
      hash
    end

    def id_list!(ids)
      fail2!('expected a list of proposal ids') unless ids.is_a?(Array)
      ids.each do |id|
        fail2!('expected proposal ids as strings') unless id.is_a?(String) && !id.empty?
      end
      ids
    end

    def report_date(report)
      return Dream.now[0, 10] unless report.is_a?(Hash) && report.key?('date') && !report['date'].nil?
      Dream::Reports.date!(report['date'])
    rescue Dream::Error
      fail2!('invalid report date')
    end

    def proposals_by_id!(report)
      fail2!('the report is not an object') unless report.is_a?(Hash)
      fail2!('the report has an invalid format') if report.key?('format') && report['format'] != 1
      proposals = report['proposals']
      fail2!('the report has no proposals list') unless proposals.is_a?(Array)
      seen = {}
      proposals.each do |proposal|
        fail2!('a proposal is not an object') unless proposal.is_a?(Hash)
        id = proposal['id']
        fail2!('a proposal has an unsafe id') unless Dream::Review.safe_id?(id)
        fail2!("duplicate proposal #{id}") if seen.key?(id)
        seen[id] = proposal
      end
      seen
    end
  end
end
