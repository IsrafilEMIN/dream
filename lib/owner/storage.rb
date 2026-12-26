module Dream
  module Owner
    module Storage
      STATES = %w[accepted rejected applied refused].freeze
      FILE_MODE = 0o644

      module_function

      def fail!(code, detail)
        raise Dream::Error.new(code, detail)
      end

      def config!(path)
        fail!(78, 'missing --config') unless path.is_a?(String) && !path.empty? && !path.include?("\0")
        fail!(77, 'config path must be absolute') unless path.start_with?('/')
        stat = begin
          File.lstat(path)
        rescue Errno::ENOENT
          fail!(78, 'config file does not exist')
        rescue SystemCallError
          fail!(77, 'config path cannot be inspected')
        end
        fail!(77, 'config file is not a regular file') unless stat.file?
        fail!(77, 'config file is not owned by this user') unless stat.uid == Process.uid
        fail!(77, 'config file is writable by group or others') unless (stat.mode & 0o022).zero?
        dir = begin
          File.lstat(File.dirname(path))
        rescue SystemCallError
          fail!(77, 'config directory cannot be inspected')
        end
        ok = dir.directory? && dir.uid == Process.uid && (dir.mode & 0o022).zero?
        fail!(77, 'config directory is not safe') unless ok
        path
      end

      def summary_path(c)
        fail!(78, 'invalid settings') unless c.is_a?(Hash)
        path = c['summary_file']
        fail!(78, 'missing summary_file') unless path.is_a?(String) && !path.empty? && !path.include?("\0")
        fail!(77, 'summary_file must be absolute') unless path.start_with?('/')
        path
      end

      def empty_document
        {'format' => 1, 'reports' => {}}
      end

      def parent_for_read(path)
        dir = File.dirname(path)
        begin
          stat = File.lstat(dir)
        rescue Errno::ENOENT, Errno::ENOTDIR
          return nil
        rescue SystemCallError
          fail!(77, 'summary directory cannot be inspected')
        end
        fail!(77, 'summary directory is not a directory') unless stat.directory?
        fail!(77, 'summary directory is writable by group or others') unless (stat.mode & 0o022).zero?
        stat
      end

      def parent_for_write!(path)
        dir = File.dirname(path)
        stat = begin
          File.lstat(dir)
        rescue Errno::ENOENT
          fail!(78, 'summary directory does not exist')
        rescue SystemCallError
          fail!(77, 'summary directory cannot be inspected')
        end
        fail!(77, 'summary directory is not a directory') unless stat.directory?
        fail!(77, 'summary directory is not owned by this user') unless stat.uid == Process.uid
        fail!(77, 'summary directory is writable by group or others') unless (stat.mode & 0o022).zero?
        fail!(77, 'summary directory is not writable by its owner') unless (stat.mode & 0o300) == 0o300
        stat
      end

      def load_document(path, owner_required = false)
        parent = owner_required ? parent_for_write!(path) : parent_for_read(path)
        return empty_document unless parent

        file = begin
          File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK)
        rescue Errno::ENOENT
          return empty_document
        rescue Errno::ELOOP, Errno::EACCES, Errno::ENOTDIR, Errno::EISDIR
          fail!(77, 'summary file is not a safe regular file')
        rescue SystemCallError
          fail!(77, 'summary file cannot be opened safely')
        end

        text = begin
          stat = file.stat
          fail!(77, 'summary file is not a regular file') unless stat.file?
          fail!(77, 'summary file is not published 0644') unless (stat.mode & 0o7777) == FILE_MODE
          fail!(77, 'summary file has more than one link') unless stat.nlink == 1
          if owner_required
            fail!(77, 'summary file is not owned by this user') unless stat.uid == Process.uid
          else
            allowed = [0, parent.uid].include?(stat.uid)
            fail!(77, 'summary file owner does not match its directory') unless allowed
          end
          file.read
        rescue Dream::Error
          raise
        rescue SystemCallError
          fail!(77, 'summary file cannot be read')
        ensure
          file.close
        end
        parse_document(text)
      end

      def parse_document(text)
        doc = JSON.parse(text)
        fail!(1, 'summary file has an invalid format') unless doc.is_a?(Hash) && doc['format'] == 1 &&
                                                              doc['reports'].is_a?(Hash)
        doc['reports'].each do |hash, record|
          fail!(1, 'summary report entry is invalid') unless hash.is_a?(String) && !hash.empty? &&
                                                            record.is_a?(Hash) && record['proposals'].is_a?(Hash)
          record['proposals'].each do |id, item|
            unless id.is_a?(String) && item.is_a?(Hash) && item['state'].is_a?(String) &&
                   STATES.include?(item['state'])
              fail!(1, 'summary proposal entry is invalid')
            end
          end
        end
        doc
      rescue JSON::ParserError
        fail!(1, 'summary file is not valid JSON')
      end

      def save_document(path, doc)
        text = JSON.generate(doc) + "\n"
        begin
          Dream.atomic(path, text, mode: FILE_MODE)
          stat = File.lstat(path)
        rescue SystemCallError
          fail!(77, 'summary file cannot be published safely')
        end
        unless stat.file? && stat.uid == Process.uid && (stat.mode & 0o7777) == FILE_MODE && stat.nlink == 1
          fail!(77, 'summary file was not published safely')
        end
        stat
      end

      def check_lock_path!(path)
        stat = begin
          File.lstat(path)
        rescue Errno::ENOENT
          return
        rescue SystemCallError
          fail!(77, 'summary lock cannot be inspected')
        end
        fail!(77, 'summary lock is not a regular file') unless stat.file?
        fail!(77, 'summary lock is not owned by this user') unless stat.uid == Process.uid
        fail!(77, 'summary lock is writable by group or others') unless (stat.mode & 0o022).zero?
      end

      def mutate(c)
        path = summary_path(c)
        parent_for_write!(path)
        lock = "#{path}.lock"
        check_lock_path!(lock)
        result = nil
        in_lock = false
        begin
          Dream.lock(lock) do
            in_lock = true
            parent_for_write!(path)
            doc = load_document(path, true)
            saved = false
            save = lambda do
              save_document(path, doc)
              saved = true
            end
            result = yield doc, save
            save.call unless saved
          end
        rescue Dream::Error
          raise
        rescue SystemCallError => error
          raise error if in_lock
          fail!(77, 'summary lock cannot be opened safely')
        end
        result
      end
    end
  end
end
