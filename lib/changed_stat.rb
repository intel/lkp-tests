#!/usr/bin/env ruby

LKP_SRC ||= ENV['LKP_SRC'] || File.dirname(__dir__)

require 'ostruct'
require "#{LKP_SRC}/lib/cache"
require "#{LKP_SRC}/lib/constant"
require "#{LKP_SRC}/lib/lkp_git"
require "#{LKP_SRC}/lib/log"
require "#{LKP_SRC}/lib/result"
require "#{LKP_SRC}/lib/stat_bounds"
require "#{LKP_SRC}/lib/statistics"
require "#{LKP_SRC}/lib/yaml"

module LKP
  class ChangedStat
    attr_reader :cs, :options

    def initialize(stat, sorted_a, sorted_b, options)
      min_b, mean_b, max_b = min_mean_max sorted_b
      min_a, mean_a, max_a = min_mean_max sorted_a

      @cs = OpenStruct.new sorted_a: sorted_a, min_a: min_a, mean_a: mean_a, max_a: max_a,
                           sorted_b: sorted_b, min_b: min_b, mean_b: mean_b, max_b: max_b,
                           stat: stat
      @options = options
      options['gap_distance'] ||= 2
    end

    %w(sorted_a min_a mean_a max_a sorted_b min_b mean_b max_b stat).each do |name|
      define_method(name) do
        cs[name]
      end
    end

    def failure?
      @failure ||= options["force_#{stat}"] || StatClassifier.function_stat?(stat)
    end

    def latency?
      @latency ||= StatClassifier.latency_stat?(stat)
    end

    def change?
      return false if options['distance'] && adjacent_integers?
      return true if options['distance'] ? distance_change? : range_change?

      log_debug "cs | cs: #{cs}" if options['trace_cause'] == stat
      false
    end

    def to_s
      cs.to_s
    end

    def log_cause(cause)
      return unless options['trace_cause'] == stat

      begin
        %w(sorted_a min_a mean_a max_a sorted_b min_b mean_b max_b stat).each do |name|
          cause = cause.gsub(name, "#{name} (#{eval name})")
        end
      rescue StandardError => e
        log_debug e.formatted_headline
      end

      log_debug "not cs | cause: #{cause}"
    end

    private

    def adjacent_integers?
      return false unless max_a.is_a?(Integer) && (min_a - max_b == 1 || min_b - max_a == 1)

      log_cause 'min_a - max_b == 1 || min_b - max_a == 1'
      log_debug "not cs | cs: #{cs}" if options['trace_cause'] == stat
      true
    end

    def distance_change?
      if sorted_a.size < 3 || sorted_b.size < 3
        small_samples_change?
      else
        large_samples_change?
      end
    end

    def small_samples_change?
      len_a = max_a - min_a
      len_b = max_b - min_b
      min_gap = [len_a, len_b].max * options['distance']

      return true if min_b - max_a > min_gap

      log_cause "NOT: min_b - max_a > min_gap (#{min_gap})"

      return true if min_a - max_b > min_gap

      log_cause "NOT: min_a - max_b > min_gap (#{min_gap})"
      false
    end

    def large_samples_change?
      gap_distance = options['gap_distance']

      return true if min_b > max_a && (min_b - max_a) > (mean_b - mean_a) / gap_distance

      log_cause "NOT: min_b > max_a && (min_b - max_a) > (mean_b - mean_a) / #{gap_distance}"

      return true if min_a > max_b && (min_a - max_b) > (mean_a - mean_b) / gap_distance

      log_cause "NOT: min_a > max_b && (min_a - max_b) > (mean_a - mean_b) / #{gap_distance}"
      false
    end

    def range_change?
      return true if min_b > mean_a && mean_b > max_a

      log_cause 'NOT: min_b > mean_a && mean_b > max_a'

      return true if min_a > mean_b && mean_a > max_b

      log_cause 'NOT: min_a > mean_b && mean_a > max_b'
      false
    end

    class << self
      include Cacheable

      # Cached per (project, remote): a Git::Base object is expensive to
      # build (its own tag list/tag order/gcommit lookups are memoized on
      # the instance, see lib/git/cache.rb) and load_base_matrix runs this
      # lookup once per test result on a busy process-unite-queue daemon.
      def project_git(project, remote)
        Git.open(project:, remote:)
      end
      cache_method :project_git

      # b/c a git repo like GIT_ROOT_DIR/linux keeps changing, it is
      # possible that a cached Git::Base object's tag list was built before
      # a new release tag (e.g. v4.3) landed on disk, so
      # release_tag_order(version) can return nil for a tag that
      # git.gcommit(commit).last_release_tag itself just returned. Drop the
      # cached object so the next project_git call re-opens the repo and
      # rebuilds its tag list from current disk state.
      def refresh_project_git(project, remote)
        key = singleton_class.cache_key(self, :project_git, project, remote)
        singleton_class.cache_store(:project_git).delete(key)
        project_git(project, remote)
      end

      def load_release_matrix(matrix_file)
        JSON.parse_cached matrix_file
      rescue StandardError => e
        log_error e
        nil
      end

      def vmlinuz_dir(kconfig, compiler, commit)
        "#{KERNEL_ROOT}/#{kconfig}/#{compiler}/#{commit}"
      end

      def load_base_matrix_for_notag_project(git, rp, axis)
        base_commit = git.first_sha
        log_debug "#{git.project} doesn't have tag, use its first commit #{base_commit} as base commit"

        rp[axis] = base_commit
        base_matrix_file = "#{rp._result_root}/matrix.json"
        unless File.exist? base_matrix_file
          log_warn "#{base_matrix_file} doesn't exist."
          return
        end

        load_release_matrix(base_matrix_file)
      end

      def load_base_matrix(matrix_path, head_matrix, options)
        matrix_path = File.realpath matrix_path
        matrix_path = File.dirname matrix_path if File.file? matrix_path
        log_debug "matrix_path is #{matrix_path}"

        rp = ResultPath.new
        rp.parse_result_root matrix_path

        puts rp if ENV['LKP_VERBOSE']
        project = options['bisect_project'] || 'linux'
        axis = options['bisect_axis'] || 'commit'

        git, remote = open_project_git(project, axis, options)
        return unless git
        return load_base_matrix_for_notag_project(git, rp, axis) if git.tag_names.empty?

        base = base_release(git, remote, rp, project, axis, matrix_path, options)
        return unless base

        matrix, tags_merged, cols = merge_release_matrices(*base, rp, axis, options)
        release_base_matrix(matrix, tags_merged, cols, rp, head_matrix, options, matrix_path)
      end

      def open_project_git(project, axis, options)
        axis_branch_name = axis == 'commit' ? options['branch'] : options[axis.sub('commit', 'branch')]
        remote = axis_branch_name.split('/')[0] if axis_branch_name

        log_debug "remote is #{remote}"
        [project_git(project, remote), remote]
      rescue StandardError => e
        log_error e
        nil
      end

      # [release tag the commit is based on, whether the commit is that tag],
      # or nil when the commit is unknown
      def release_version(git, project, commit)
        return unless git.commit_exist? commit

        version, is_exact_match = git.gcommit(commit).last_release_tag
        log_debug "project: #{project}, version: #{version}, is_exact_match: #{is_exact_match}"
        [version, is_exact_match]
      rescue StandardError => e
        log_error e
        nil
      end

      # FIXME: remove it later; or move it somewhere in future
      def kernel_context_version(rp, commit)
        context_file = "#{vmlinuz_dir(rp['kconfig'], rp['compiler'], commit)}/context.yaml"
        return unless File.exist? context_file

        YAML.load_file(context_file)['rc_tag']
      end

      # [git, release tag, whether the commit is that tag, order of the tag],
      # or nil when one of them is unknown
      def base_release(git, remote, rp, project, axis, matrix_path, options)
        commit = rp[axis]

        version_info = release_version(git, project, commit)
        return unless version_info

        version, is_exact_match = version_info
        if project == 'linux' && !version
          version = kernel_context_version(rp, commit)
          unless version
            log_error "Cannot get base RC commit for #{commit}"
            return
          end

          is_exact_match = false
        end

        order = git.release_tag_order(version)
        unless order
          git = refresh_project_git(project, remote)
          version, is_exact_match = git.gcommit(commit).last_release_tag
          order = git.release_tag_order(version)

          # FIXME: rli9 after above change, below situation is not reasonable, keep it for debugging purpose now
          unless order
            log_error('unknown version matrix', version:, matrix_path:, options:)
            return
          end
        end

        [git, version, is_exact_match, order]
      end

      # the file of the release matrix, or nil when it does not exist
      def release_matrix_file(git, rp, axis, tag)
        rp[axis] = tag
        matrix_file = "#{rp._result_root}/matrix.json"
        return matrix_file if File.exist? matrix_file

        rp[axis] = git.release_shas_by_tag[tag]
        return unless rp[axis]

        matrix_file = "#{rp._result_root}/matrix.json"
        matrix_file if File.exist? matrix_file
      end

      # [matrix of the release tags, the tags merged, number of columns merged]
      def merge_release_matrices(git, version, is_exact_match, order, rp, axis, options)
        matrix = {}
        tags_merged = []
        cols = 0

        git.release_tags_with_order.each do |tag, o|
          break if tag == 'v4.16-rc7' # kbuild doesn't support to build kernel < v4.16
          next if o >  order
          next if o == order && is_exact_match
          next if is_exact_match && tag =~ /^#{version}-rc[0-9]+$/
          break if tag =~ /\.[0-9]+$/ && tags_merged.size >= 2 && cols >= 6

          base_matrix_file = release_matrix_file(git, rp, axis, tag)
          next unless base_matrix_file

          log_debug "base_matrix_file: #{base_matrix_file}"
          rc_matrix = load_release_matrix base_matrix_file
          next unless rc_matrix

          add_stats_to_matrix(rc_matrix, matrix)
          tags_merged << tag

          options['base_matrixes'] ||= {}
          options['base_matrixes'][tag] = rc_matrix

          cols += (rc_matrix['stats_source'] || []).size
          break if tags_merged.size >= 3 && cols >= 9
          break if tag =~ /-rc1$/ && cols >= 3
        end

        [matrix, tags_merged, cols]
      end

      def release_base_matrix(matrix, tags_merged, cols, rp, head_matrix, options, matrix_path)
        if matrix.empty?
          log_debug "no release matrix was found: #{matrix_path}"
          nil
        elsif cols >= 3 ||
              (cols >= 1 && functional_test?(rp['testcase'])) ||
              head_matrix['last_state.is_incomplete_run'] ||
              head_matrix['dmesg.boot_failures'] ||
              head_matrix['stderr.has_stderr']
          log_debug "compare with release matrix: #{matrix_path} #{tags_merged}"
          options['good_commit'] = tags_merged.first
          matrix
        else
          log_debug "release matrix too small: #{matrix_path} #{tags_merged}"
          nil
        end
      end
    end
  end
end
