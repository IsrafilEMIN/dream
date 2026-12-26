module Dream
  module Review
    module Targets
      module_function

      def read(c)
        targets = []
        skipped = []
        Array(c['targets']).each do |target|
          name = target.is_a?(Hash) ? target['name'] : nil
          if !target.is_a?(Hash) || !name.is_a?(String) || !target['path'].is_a?(String) || target['path'].empty?
            skipped << "target #{name}: invalid target settings"
            next
          end
          begin
            targets << read_target(target, c['timeout'])
          rescue Dream::Error => error
            skipped << "target #{name}: #{error.message}"
          end
        end
        [targets, skipped]
      end

      def read_target(target, timeout)
        name = target['name']
        path = target['path']
        patterns = Array(target['files'])
        patterns.each do |pattern|
          unless pattern.is_a?(String) && safe_pattern?(pattern)
            raise Dream::Error.new(1, 'has an unsafe allowed file path')
          end
        end
        begin
          rev = git(path, ['rev-parse', '--verify', 'HEAD'], timeout).strip
          unless rev.match?(/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/)
            raise Dream::Error.new(1, 'has an invalid git HEAD hash')
          end
          tree = git(path, ['ls-tree', '-r', '--name-only', '-z', rev], timeout).split("\0").reject(&:empty?)
          files = []
          seen = {}
          patterns.each do |pattern|
            matches = if pattern.end_with?('/')
                        tree.select { |entry| entry.start_with?(pattern) }
                      else
                        [pattern]
                      end
            matches.sort.each do |file|
              next if seen[file]
              seen[file] = true
              content = tree.include?(file) ? git(path, ['show', "#{rev}:#{file}"], timeout) : nil
              content = content.dup.force_encoding('UTF-8').scrub if content
              files << { path: file, content: content }
            end
          end
          { name: name, path: path, base_rev: rev, patterns: patterns, files: files }
        rescue Dream::Error
          raise Dream::Error.new(1, 'cannot read git HEAD or allowed files')
        end
      end

      def git(path, args, timeout)
        Dream.command(['git', '-C', path, *args], '', timeout)
      end

      def safe_pattern?(pattern)
        return false if pattern.empty? || pattern.start_with?('/', '-')
        return false if pattern.include?('\\') || pattern.include?("\0") || pattern.match?(/[[:cntrl:]]/)
        parts = pattern.split('/', -1)
        parts.pop if pattern.end_with?('/')
        !parts.empty? && parts.none? do |part|
          part.empty? || part == '.' || part == '..' || part.downcase == '.git'
        end
      end
    end
  end
end
