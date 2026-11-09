LKP_SRC ||= ENV['LKP_SRC'] || File.dirname(__dir__)

require 'fileutils'

module LKP
  # Queries on a directory that a class names with +path+: include it for an
  # instance per directory, extend it for the class's own directory. It does
  # not define to_s, so extending a class keeps its own to_s and inspect.
  module Dirable
    # with no names, whether the directory itself exists
    def exist?(*names)
      File.exist?(content_path(*names))
    end

    def content_path(*names)
      File.join(path, *names)
    end

    # the size of a non-empty entry, nil if it is missing or empty
    def size?(*names)
      File.size?(content_path(*names))
    end

    def directory?(*names)
      File.directory?(content_path(*names))
    end

    def file?(*names)
      File.file?(content_path(*names))
    end

    def symlink?(*names)
      File.symlink?(content_path(*names))
    end

    # true if the directory has nothing in it; raises Errno::ENOENT if it is gone
    def empty?(*names)
      Dir.empty?(content_path(*names))
    end

    def mtime(*names)
      File.mtime(content_path(*names))
    end

    # the stat of the entry itself, a link is not followed; nil if it is gone
    def lstat(*names)
      File.lstat(content_path(*names))
    rescue SystemCallError
      nil
    end

    # whether the entry changed less than +seconds+ ago; false if it is gone
    def changed_within?(seconds, *names)
      Time.now.to_i < mtime(*names).to_i + seconds
    rescue SystemCallError
      false
    end

    def read(*names)
      File.read(content_path(*names))
    end

    def write(name, content)
      File.write(content_path(name), content)
    end

    # the names in the directory, none if it does not exist
    def children
      Dir.children(path)
    rescue Errno::ENOENT
      []
    end

    # the names of the real subdirectories (symlinks are skipped), only the empty
    # ones with +empty+; none if the directory does not exist
    def child_dirs(empty: false)
      children.select do |name|
        directory?(name) && !symlink?(name) && (!empty || empty?(name))
      end
    end

    def chmod(mode)
      FileUtils.chmod(mode, path)
    end

    def touch(*names)
      FileUtils.touch(content_path(*names))
    end

    # create the directory, or the directories +names+ below it, with their parents;
    # +options+ are those of FileUtils.mkdir_p, e.g. verbose: true
    def mkdir_p(*names, **options)
      FileUtils.mkdir_p(content_path(*names), **options)
    end

    # remove the directory, or the entries +names+ in it, with their content;
    # +options+ are those of FileUtils.rm_rf, e.g. verbose: true
    def remove(*names, **options)
      FileUtils.rm_rf(content_path(*names), **options)
    end

    def glob(*patterns)
      Dir.glob(content_path(*patterns))
    end

    class << self
      def included(mod)
        class << mod; include ClassMethods; end
      end
    end

    module ClassMethods
      def probe_content_path(content_path)
        ['', '.xz', '.gz'].map { |suffix| content_path + suffix }
                          .find { |path| File.exist? path }
      end

      def open_content(content_path, &)
        if content_path.end_with? '.gz'
          Zlib::GzipReader.open(content_path, &)
        elsif content_path.end_with? '.xz'
          IO.popen("xzcat #{content_path}", &)
        else
          File.open(content_path, &)
        end
      end
    end
  end
end
