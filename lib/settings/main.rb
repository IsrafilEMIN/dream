module Dream
  module Settings
    module_function

    def reject(field)
      raise Error.new(78, "invalid or unknown field #{field}")
    end

    def string?(s)
      s.is_a?(String) && !s.strip.empty? && !s.include?("\0")
    end

    def argv?(args)
      args.is_a?(Array) && !args.empty? && args.all? { |arg| string?(arg) }
    end

    def load(path)
      reject('--config') unless string?(path) && File.file?(path)
      raw = YAML.safe_load(File.read(path))
      reject('--config') unless raw.is_a?(Hash)
      defaults = SPEC.fetch('settings')
      (raw.keys - defaults.keys).each { |key| reject(key) }
      c = defaults.merge(raw)
      c['config_path'] = File.expand_path(path)
      base = File.dirname(c['config_path'])
      %w[data_dir sessions_dir report_dir summary_file].each do |key|
        next if c[key].nil? && !raw.key?(key)
        reject(key) unless string?(c[key])
        c[key] = File.expand_path(c[key], base)
      end
      c['report_dir'] ||= File.join(c['data_dir'], 'reports')
      %w[log_days timeout window_max_days digest_max_bytes].each do |key|
        reject(key) unless c[key].is_a?(Integer) && c[key].positive?
      end
      %w[sessions_cmd model_cmd alert].each { |k| reject(k) if raw.key?(k) && !argv?(c[k]) }
      reject('instructions') unless c['instructions'].is_a?(String)
      reject('targets') unless c['targets'].is_a?(Array)
      names = {}
      c['targets'].each do |target|
        reject('targets') unless target.is_a?(Hash)
        (target.keys - SPEC['target']).each { |key| reject("targets.#{key}") }
        name = target['name']
        reject('targets.name') unless string?(name) && name.bytesize <= 200 && !name.match?(/[[:cntrl:]]/) && !names[name]
        names[name] = true
        reject('targets.path') unless string?(target['path'])
        target['path'] = File.expand_path(target['path'], base)
        files = target['files']
        reject('targets.files') unless files.is_a?(Array) && !files.empty? && files.all? do |file|
          string?(file) && !file.start_with?('-') && Review.safe_file?(file.delete_suffix('/'))
        end
        reject('targets.apply_cmd') if target.key?('apply_cmd') && !argv?(target['apply_cmd'])
      end
      c
    rescue Psych::Exception, SystemCallError, ArgumentError, EncodingError
      reject('--config')
    end
  end
end
