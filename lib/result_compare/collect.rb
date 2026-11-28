class ResultCompare
  module Collect
    private

    def setup_project
      return unless @opt_dimension =~ /_commit$/

      @project = @opt_dimension.sub(/_.*$/, '')
      @opt_dimension = 'commit'
    end

    def get_json_field(file, key, is_rt)
      matrix = JSON.parse_cached file, cache: true

      if is_rt
        # convert stats.json data structure to that of matrix.json
        nmatrix = {}
        matrix.each do |k, v|
          nmatrix[k] = [v]
        end
      else
        nmatrix = matrix
      end
      samples_fill_missing_zeros(nmatrix, key)
    end

    def path_selected?(path)
      @opt_grep.all? { |re| path =~ re } && @opt_vgrep.none? { |re| path =~ re }
    end

    # [the value of the dimension of the result path, the path params split
    # around it], or nil when the testcase has no such parameter
    def result_path_dim(result_path)
      return [result_path[@opt_dimension], nil] if @dim_not_a_param

      @params ||= YAML.load_file result_path.params_file
      return unless @params.key? @opt_dimension

      path_params = result_path['path_params'].partition Regexp.new "\\b-?(#{@params[@opt_dimension].join('|')})-?\\b"
      dim = path_params[1]
      dim[0] = '' if dim[0] == '-'
      dim[-1] = '' if dim[-1] == '-'
      [dim, path_params]
    end

    def add_stats(path)
      return false unless path_selected?(path)

      is_rt = File.basename(path) =~ /^[0-9]{1,3}$/
      stats_json = if is_rt
                     "#{path}/stats.json"
                   else
                     "#{path}/matrix.json"
                   end
      unless File.exist? stats_json
        # No need for a warning here.
        # $stderr.puts stats_json + ' does not exist'
        return
      end

      field_value = get_json_field(stats_json, @opt_field, is_rt)
      if field_value.nil? || field_value == ''
        # $stderr.puts "#{stats_json}: no such field: #{@opt_field}"
        field_value = 0
      end

      result_path = ResultPath.new
      return unless result_path.parse_result_root(File.realpath(path), is_local_run: local_run?)

      dim_info = result_path_dim(result_path)
      return unless dim_info

      dim, path_params = dim_info

      unless @dims.key?(dim)
        @dims[dim] = dim_name(dim)
        @first_dim ||= dim
      end
      if @dim_not_a_param
        result_path[@opt_dimension] = @first_dim
      else
        result_path['path_params'] = path_params[0] + @first_dim + path_params[2]
      end
      _rt = result_path._result_root
      if @cases.key?(_rt)
        @cases[_rt][dim] = field_value
      else
        @cases[_rt] = { dim => field_value }
      end
    end

    def add_result_root(result_root)
      @opt_grep.each  { |re| return nil if result_root !~ re }
      @opt_vgrep.each { |re| return nil if result_root =~ re }

      begin
        _result_root = File.dirname result_root
      rescue ArgumentError
        # ArgumentError: string contains null byte
        return
      end

      return unless @_result_root_saved.add? _result_root

      @longest_dims.each do |dim|
        if dim.empty?
          key = _result_root
          @_result_root_tuple[key] << _result_root unless @_result_root_tuple[key].empty?
          return nil
        elsif _result_root.index(dim)
          key = _result_root.sub(/-?#{dim}-?/, '')
          @_result_root_tuple[key] << _result_root
          return nil
        end
      end
    end

    def setup_test_group(_result_root)
      result_path = ResultPath.new
      result_path.parse_result_root _result_root
      test = result_path.test_desc @opt_dimension, @dim_not_a_param
      @tests.add test
    end

    def setup_result_root_hash
      ENV['LC_ALL'] = 'C'

      @opt_dims.each do |dim|
        Bash.safe_grep("grep -h -r -F -e '#{dim}' #{KTEST_PATHS_DIR}").each_line do |result_root|
          result_root.chomp!
          result_root.chomp! '/'
          add_result_root result_root
        end
      end

      @_result_root_tuple.delete_if { |_k, v| v.size <= 1 }
      puts "tests: #{@_result_root_tuple.size}\n"
    end

    def setup_changed_stats
      @_result_root_tuple.each do |k, v|
        matrix_file1 = "#{v[0]}/matrix.json"
        matrix_file2 = "#{v[-1]}/matrix.json"
        next unless File.exist? matrix_file1
        next unless File.exist? matrix_file2

        if @opt_index
          process_index_stats(k, v, matrix_file1, matrix_file2)
          next
        end

        changed_stats = get_changed_stats matrix_file2, matrix_file1, @options
        next unless changed_stats && !changed_stats.empty?

        changed_stats.each do |stat, record|
          next if @opt_field && stat !~ /#{@opt_field}/

          if @opt_save_changes
            result_root = "#{File.dirname matrix_file2}/0"
            result_path = ResultPath.new
            result_path.parse_result_root result_root

            record['result_root']  = result_root
            record['_result_root'] = File.dirname result_root
            record['tbox_group']   = result_path['tbox_group']
            record['testbox']      = result_path['tbox_group']
            record['commit']       = result_path['commit']
            # silent get_avg_run_time warnning
            record['run_time']     = 0

            @all_changed_stats.push record
            next
          end

          @changed_stats[stat][k] = v
          @stat_records[stat] << record
        end

        setup_test_group v[0]
        setup_test_group v[-1]
      end
    end

    def show_one_stat(stat)
      @opt_field = stat
      _result_root_tuple = @changed_stats[stat]
      _result_root_tuple.each_value do |v|
        v.each { |_result_root| add_stats _result_root }
      end
    end

    def setup_longest_dims
      if @opt_dimension =~ /^(.*_)?commit$/
        git = Git.open(project: @project, working_dir: GIT_WORK_TREE) if Dir.exist?(GIT_WORK_TREE)
        unless git
          puts 'info: "export LKP_GIT_WORK_TREE=/path/to/project/git/repo/" to enable parsing non-sha1 commit names.' if ARGV.any? { |v| !Git.sha1_40?(v) }
          puts 'info: "export LKP_GIT_WORK_TREE=/path/to/project/git/repo/" to enable guessing what to compare.' if ARGV.size == 1
        end

        @opt_dims = ARGV.map { |v| git ? git.gcommit(v).sha : v }
        if ARGV.size == 1 && git
          if ARGV[0].index('/') # looks like a branch? compare its BASE_RC..HEAD
            tag = git.gcommit(@opt_dims[0]).base_rc_tag
            @opt_dims.unshift git.gcommit(tag).sha
          elsif Git.sha1_40?(ARGV[0]) # compare with parent commit(s)
            # FIXME rli9 deduce project info from opt_dimensions
            git.gcommit(ARGV[0]).parent_shas.reverse_each { |parent| @opt_dims.unshift parent }
          elsif @opt_index
            @opt_dims.unshift git.gcommit(PERF_INDEX_KENREL).sha
          end
        end
        @longest_dims = @opt_dims
      else
        @opt_dims = ARGV
        @opt_dims.unshift PERF_INDEX_KCONFIG if ARGV.size == 1 && @opt_index
        @longest_dims = @opt_dims.sort { |a, b| b.length <=> a.length }
      end
    end

    def setup_dims
      setup_longest_dims

      if @opt_save_changes
        if @opt_dimension !~ /^(.*_)?commit$/
          puts 'error: -s/--save-changes works only with commit comapre'
          exit 1
        end

        if @opt_dims.size != 2
          puts 'error: -s/--save-changes works only with 2 commits'
          exit 1
        end

        commit_is_ancestor = false

        [
          [@opt_dims[0], @opt_dims[1]],
          [@opt_dims[1], @opt_dims[0]]
        ].each do |dim|
          system "#{GIT} merge-base --is-ancestor #{dim[0]} #{dim[1]}"
          next unless $CHILD_STATUS.success?

          @opt_dims = dim
          commit_is_ancestor = true
          break
        end

        unless commit_is_ancestor
          puts "error: #{@opt_dims[0]} and #{@opt_dims[1]} not in acestor relation; comparation between them makes no sense"
          exit 1
        end
      end

      @opt_dims.each do |dim|
        if @dims[dim]
          puts "#{dim}(#{dim_name(dim)}) already exists in compare list"
          next
        end

        @dims[dim] = dim_name(dim)
        @first_dim ||= dim
      end
    end
  end
end
