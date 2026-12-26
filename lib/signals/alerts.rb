module Dream
  module Signals
    module Alerts
      TIMEOUT = 30

      module_function

      def deliver(c, status)
        command = c['alert']
        return if command.nil? || command.empty?

        path = state_path(c)
        lock = File.join(c['data_dir'], 'state', 'alerts.lock')
        Dream.lock(lock) do
          state = load_state(path)
          changed = reconcile(state, status)
          persist(path, state) if changed
          drain(path, state, command)
        end
      rescue Dream::Error => error
        raise unless error.code == 75
      end

      def state_path(c)
        File.join(c['data_dir'], 'state', 'alerts.json')
      end

      def load_state(path)
        doc = File.file?(path) ? JSON.parse(File.binread(path)) : nil
        active = {}
        if doc.is_a?(Hash) && doc['active'].is_a?(Hash)
          doc['active'].each do |id, message|
            next unless message.is_a?(Hash)

            value = fields(message)
            value['id'] = Text.clean(id, 120)
            next if value['id'].empty?

            active[value['id']] = value
          end
        end
        pending = []
        if doc.is_a?(Hash) && doc['pending'].is_a?(Array)
          doc['pending'].each do |event|
            next unless event.is_a?(Hash) && %w[begin end].include?(event['event'].to_s)

            value = fields(event)
            next if value['id'].empty?

            pending << payload(event['event'].to_s, value)
          end
        end
        {'format' => 1, 'active' => active, 'pending' => pending}
      rescue JSON::ParserError, SystemCallError
        {'format' => 1, 'active' => {}, 'pending' => []}
      end

      def persist(path, state)
        Dream.atomic(path, JSON.generate(state) + "\n")
      end

      def reconcile(state, status)
        current = {}
        list = status.is_a?(Hash) && status['messages'].is_a?(Array) ? status['messages'] : []
        list.each do |message|
          next unless message.is_a?(Hash)

          value = fields(message)
          next if value['id'].empty?

          current[value['id']] = value
        end
        active = state['active']
        changed = false
        (active.keys - current.keys).sort.each do |id|
          value = fields(active[id])
          value['id'] = id if value['id'].empty?
          state['pending'] << payload('end', value)
          active.delete(id)
          changed = true
        end
        current.each do |id, value|
          if active.key?(id)
            next if active[id] == value

            active[id] = value
            changed = true
          else
            active[id] = value
            state['pending'] << payload('begin', value)
            changed = true
          end
        end
        changed
      end

      def fields(message)
        source = message.is_a?(Hash) ? message : {}
        {
          'id' => Text.clean(source['id'], 120),
          'text' => Text.clean(source['text']),
          'do' => Text.clean(source['do'], 200),
          'since' => Text.clean(source['since'], 80)
        }
      end

      def payload(event, value)
        {
          'format' => 1,
          'program' => 'dream',
          'event' => event,
          'id' => value['id'],
          'text' => value['text'],
          'do' => value['do'],
          'since' => value['since']
        }
      end

      def drain(path, state, command)
        until state['pending'].empty?
          event = state['pending'].first
          begin
            Dream.command(command, JSON.generate(event) + "\n", TIMEOUT)
          rescue StandardError
            break
          end
          state['pending'].shift
          persist(path, state)
        end
      end
    end
  end
end
