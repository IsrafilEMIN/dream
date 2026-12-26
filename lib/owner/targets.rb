module Dream
  module Owner
    module Targets
      REV = /\A[0-9a-f]{40,64}\z/.freeze

      module_function

      def fail!(code, detail)
        raise Dream::Error.new(code, detail)
      end

      def find_target(c, name)
        target = c['targets'].find { |item| item.is_a?(Hash) && item['name'] == name }
        fail!(2, "unknown target #{name}") unless target
        target
      end

      def allowed_file?(target, file)
        return false unless Dream::Review.safe_file?(file)
        Array(target['files']).any? do |entry|
          next false unless entry.is_a?(String)
          if entry.end_with?('/')
            file.start_with?(entry) && file.length > entry.length
          else
            file == entry
          end
        end
      end

      def apply_proposal(c, report, proposal, cache, record)
        name = proposal['target']
        target = find_target(c, name)
        file = proposal['file']
        fail!(2, "file #{file} is not allowed for target #{name}") unless allowed_file?(target, file)
        timeout = c['timeout']
        state = cache[name] ||= init_state(target, timeout)
        fail!(2, "#{file} was already changed by this apply") if state['changed'].key?(file.downcase)
        worktree_file(state['path'], file)
        trusted = resolve_base(state, proposal, file, timeout, report, record)
        result = if target['apply_cmd']
                   apply_command(target, state, proposal, trusted, timeout)
                 else
                   apply_git(report, proposal, state, trusted, timeout)
                 end
        state['head'] = result['head']
        state['changed'][file.downcase] = true
        result
      end

      def init_state(target, timeout)
        name = target['name']
        path = target['path']
        stat = begin
          File.lstat(path)
        rescue Errno::ENOENT
          fail!(2, "target #{name} does not exist")
        rescue SystemCallError
          fail!(77, "target #{name} cannot be inspected")
        end
        fail!(77, "target #{name} is not a plain directory") unless stat.directory?
        fail!(77, "target #{name} is not owned by this user") unless stat.uid == Process.uid
        fail!(77, "target #{name} is writable by group or others") unless (stat.mode & 0o022).zero?
        top = git(path, ['rev-parse', '--show-toplevel'], timeout, 2).strip
        begin
          same = File.realpath(top) == File.realpath(path)
        rescue SystemCallError
          same = false
        end
        fail!(2, "target #{name} is not a git folder") unless same
        head = current_head(path, timeout)
        {'name' => name, 'path' => path, 'head' => head, 'changed' => {}}
      end

      def raw_git(path, args, timeout)
        Dream.command(['git', '-C', path, '--literal-pathspecs', *args], '', timeout)
      end

      def git(path, args, timeout, code)
        raw_git(path, args, timeout)
      rescue Dream::Error => error
        raise if [69, 124].include?(error.code)
        fail!(code, 'target git command failed')
      end

      def current_head(path, timeout)
        head = git(path, ['rev-parse', '--verify', 'HEAD^{commit}'], timeout, 2).strip
        fail!(2, 'target has no HEAD commit') unless head.match?(REV)
        head
      end

      def ancestor?(path, from, to, timeout)
        common = raw_git(path, ['merge-base', from, to], timeout).strip
        common == from
      rescue Dream::Error => error
        raise if [69, 124].include?(error.code)
        false
      end

      def resolve_base(state, proposal, file, timeout, report, record)
        path = state['path']
        name = state['name']
        head = current_head(path, timeout)
        fail!(2, "target #{name} HEAD changed during apply") unless head == state['head']
        base = proposal['base_rev']
        unless base.is_a?(String) && base.match?(REV)
          fail!(2, "proposal #{proposal['id']} has an invalid base_rev")
        end
        return head if base == head
        fail!(2, "target #{name} HEAD is not the proposal base revision") unless ancestor?(path, base, head, timeout)
        verify_applied_chain(path, name, base, head, timeout, report, record)
        changed = git(path, ['diff', '--name-only', '-z', base, head, '--', file], timeout, 2)
        fail!(2, "#{file} changed since the proposal base") unless changed.split("\0").reject(&:empty?).empty?
        head
      end

      def verify_applied_chain(path, name, base, head, timeout, report, record)
        commits = git(path, ['rev-list', "#{base}..#{head}"], timeout, 2).lines.map(&:strip).reject(&:empty?)
        fail!(2, "target #{name} HEAD is not the proposal base revision") if commits.empty?
        by_id = report['proposals'].each_with_object({}) do |item, out|
          out[item['id']] = item if item.is_a?(Hash)
        end
        commits.each do |commit|
          proven = record['proposals'].any? do |id, item|
            next false unless item.is_a?(Hash) && item['state'] == 'applied' && item['commit'] == commit
            proposal = by_id[id]
            proposal && proposal['target'] == name
          end
          fail!(2, "target #{name} history contains a commit not applied from this report") unless proven
        end
      end

      def worktree_file(path, file)
        parts = file.split('/')
        current = path
        parts.each_with_index do |part, index|
          current = File.join(current, part)
          stat = begin
            File.lstat(current)
          rescue Errno::ENOENT
            return File.join(path, *parts)
          rescue SystemCallError
            fail!(77, "cannot inspect #{file}")
          end
          if index < parts.length - 1
            fail!(2, "path #{file} has a link or file in the way") unless stat.directory?
          else
            fail!(2, "path #{file} is a link or directory") unless stat.file?
          end
        end
        File.join(path, *parts)
      end

      def make_parent_dirs(path, dir)
        relative = dir.sub(/\A#{Regexp.escape(path)}\/?/, '')
        return if relative.empty?

        current = path
        relative.split('/').each do |part|
          current = File.join(current, part)
          stat = begin
            File.lstat(current)
          rescue Errno::ENOENT
            begin
              Dir.mkdir(current, 0o755)
            rescue SystemCallError
              fail!(1, 'could not create folder for target file')
            end
            next
          rescue SystemCallError
            fail!(77, 'cannot inspect target folder')
          end
          fail!(2, 'target folder has a link in the way') unless stat.directory?
        end
      end

      def apply_git(report, proposal, state, trusted, timeout)
        path = state['path']
        file = proposal['file']
        fail!(2, "target #{state['name']} has uncommitted changes") unless git(path, ['status', '--porcelain'], timeout, 2).empty?
        head = current_head(path, timeout)
        fail!(2, "target #{state['name']} HEAD changed during apply") unless head == trusted
        push = push_target(path, timeout)

        full = worktree_file(path, file)
        existed = begin
          File.lstat(full).file?
        rescue Errno::ENOENT
          false
        end
        tracked = !git(path, ['ls-tree', 'HEAD', '--', file], timeout, 2).strip.empty?
        fail!(2, "#{file} exists but is not tracked") if existed && !tracked
        fail!(2, "#{file} is tracked but missing") if !existed && tracked

        new_bytes = proposal['change'].b
        old_bytes = existed ? File.binread(full) : nil
        old_mode = existed ? ((File.lstat(full).mode & 0o777) & ~0o022) : 0o644
        fail!(2, "proposal makes no change to #{file}") if existed && old_bytes == new_bytes

        begin
          make_parent_dirs(path, File.dirname(full))
          Dream.atomic(full, proposal['change'])
          File.open(full, File::WRONLY | File::NOFOLLOW) do |handle|
            handle.chmod(old_mode)
            handle.fsync
          end
          git(path, ['add', '--', file], timeout, 1)
          staged = git(path, ['diff', '--cached', '--name-only', '-z'], timeout, 1).split("\0").reject(&:empty?)
          fail!(2, "unexpected staged files for #{file}") unless staged == [file]
          date = report['date'].to_s.empty? ? Dream.now[0, 10] : report['date']
          git(path, ['commit', '--quiet', '-m', "dream #{date}: proposal #{proposal['id']}", '--', file], timeout, 1)
        rescue Dream::Error => error
          restore_failed_write(path, head, full, file, existed, old_bytes, old_mode, new_bytes, timeout)
          raise error
        rescue SystemCallError
          restore_failed_write(path, head, full, file, existed, old_bytes, old_mode, new_bytes, timeout)
          fail!(1, "could not write #{file}")
        end

        new_head = current_head(path, timeout)
        fail!(1, 'git commit did not create a new revision') unless new_head != head
        push!(path, timeout, push, new_head)
        {'head' => new_head, 'commit' => new_head}
      end

      def restore_failed_write(path, head, full, file, existed, old_bytes, old_mode, new_bytes, timeout)
        return unless current_head(path, timeout) == head
        return unless File.binread(full) == new_bytes
        if existed
          Dream.atomic(full, old_bytes)
          File.open(full, File::WRONLY | File::NOFOLLOW) do |handle|
            handle.chmod(old_mode)
            handle.fsync
          end
          git(path, ['add', '--', file], timeout, 1)
        else
          File.unlink(full)
          git(path, ['rm', '--cached', '--ignore-unmatch', '--quiet', '--', file], timeout, 1)
        end
      rescue Dream::Error, SystemCallError
        nil
      end

      def push_target(path, timeout)
        remotes = git(path, ['remote'], timeout, 2).lines.map(&:strip).reject(&:empty?)
        fail!(2, 'target has no remote to push to') if remotes.empty?
        branch = begin
          git(path, ['symbolic-ref', '--short', '-q', 'HEAD'], timeout, 2).strip
        rescue Dream::Error => error
          raise error if [69, 124].include?(error.code)
          ''
        end
        fail!(2, 'target has no branch to push') if branch.empty?
        upstream = begin
          git(path, ['rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{upstream}'], timeout, 2).strip
        rescue Dream::Error => error
          raise error if [69, 124].include?(error.code)
          ''
        end
        if upstream.empty?
          fail!(2, 'target has no upstream and no origin remote') unless remotes.include?('origin')
          return {'remote' => 'origin', 'set_upstream' => true,
                  'refspec' => "refs/heads/#{branch}:refs/heads/#{branch}"}
        end
        remote, remote_branch = upstream.split('/', 2)
        if remote.nil? || remote.empty? || remote_branch.nil? || remote_branch.empty? ||
           !remotes.include?(remote)
          fail!(2, 'target upstream remote is missing')
        end
        {'remote' => remote, 'set_upstream' => false, 'refspec' => "HEAD:refs/heads/#{remote_branch}"}
      end

      def push!(path, timeout, push, commit)
        args = ['push', '--porcelain']
        args << '-u' if push['set_upstream']
        args << push['remote'] << push['refspec']
        raw_git(path, args, timeout)
      rescue Dream::Error => error
        fail!(124, 'target push timed out') if error.code == 124
        fail!(69, "target push failed; commit #{commit} remains local")
      rescue SystemCallError
        fail!(69, "target push failed; commit #{commit} remains local")
      end

      def apply_command(target, state, proposal, trusted, timeout)
        payload = {
          'id' => proposal['id'],
          'target' => proposal['target'],
          'base_rev' => trusted,
          'file' => proposal['file'],
          'change' => proposal['change'],
          'reason' => proposal['reason']
        }
        begin
          Dream.command(target['apply_cmd'], JSON.generate(payload), timeout)
        rescue Dream::Error => error
          fail!(error.code, "target #{state['name']} apply command failed")
        rescue SystemCallError
          fail!(1, "target #{state['name']} apply command failed")
        end
        new_head = current_head(state['path'], timeout)
        unless new_head == trusted || ancestor?(state['path'], trusted, new_head, timeout)
          fail!(2, "target #{state['name']} HEAD changed unexpectedly after apply command")
        end
        result = {'head' => new_head}
        result['commit'] = new_head unless new_head == trusted
        result
      end
    end
  end
end
