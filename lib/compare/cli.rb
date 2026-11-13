module Compare
  module Cli
    def argv_parser(options, msearch_axes, job_dirs)
      OptionParser.new do |opts|
        opts.banner = 'Usage: ncompare [options] <commit>...
       ncompare [options] -s <axes> [-s <axes>] [-o <axes>]'
        opts.separator ''
        opts.separator 'options:'

        opts.on('-c <compare_axis_keys>',
                '--compare-axis-keys <compare_axis_keys>',
                'Compare Axis keys') do |compare_axis_keys|
          options[:compare_axis_keys] = compare_axis_keys.split(',')
        end

        opts.on('-s <search-axes>', '--search <search-axes>',
                'Search Axes') do |search_axes|
          msearch_axes << DataStore::Layout.axes_from_string(search_axes)
        end

        opts.on('-o <search-axes>', '--override-search <search-axes>',
                'Search Axes') do |search_axes|
          search_axes = DataStore::Layout.axes_from_string(search_axes)
          options[:compare_different_rts] = true if search_axes.many?
          prev_axes = msearch_axes[-1] || {}
          msearch_axes << prev_axes.merge(search_axes)
        end

        opts.on('-j <job dir>', '--job-dir <job dir>', 'Job Directory') do |jd|
          job_dirs << jd
        end

        opts.on('-m', '--more', 'more stats as compare result') do
          options[:more_stats] = true
        end

        opts.on('-p <value>', '--perf-profile-threshold=<value>', 'perf-profile compare threshold') do |val|
          options[:perf_profile_threshold] = val.to_f
        end

        opts.on('-a', '--all', 'compare all stats') do
          options[:use_all_stat_keys] = true
        end

        opts.on('-k', '--kpi', 'compare kpi stats only') do
          options[:filter_kpi_stat_keys] = true
        end

        opts.on_tail('-h', '--help', 'Show this message') do
          puts opts
          throw :help
        end
      end
    end

    def searched_result_roots(commits, msearch_axes)
      if msearch_axes.empty?
        msearch_axes = commits.map do |c|
          { COMMIT_AXIS_KEY => c.to_s }
        end
      end

      msearch_axes.map do |axes|
        axes = axes_gcommit axes
        NMResultRootCollection.new(axes).to_a
      end.flatten
    end

    # the runs of one result root that the job directories are
    def compared_runs(job_dirs, result_root)
      path = result_root.mresult_root_path
      job_dirs.filter_map do |job_dir|
        dir = job_dir.sub(/\/$/, '')
        "#{path}/#{dir.split('/').last}" == File.realpath(dir) ? dir.split('/').last : nil
      end
    end

    def job_dirs_result_roots(job_dirs, options)
      job_name = '*.yaml'
      if job_dirs.many?
        options[:compare_different_rts] = true
        job_name = 'job.yaml'
      end
      rts = job_dirs.map do |job_dir|
        each_job_in_dir(job_dir, job_name).map do |job|
          MResultRootTableSet.instance.open_node job.axes
        end
      end.flatten
      rts.select!(&:exist?)

      options[:compare_runs] = compared_runs(job_dirs, rts.first) if rts.uniq.size == 1
      rts
    end

    private :argv_parser, :searched_result_roots, :compared_runs, :job_dirs_result_roots

    def parse_argv(argv)
      options = {
        compare_axis_keys: [COMMIT_AXIS_KEY]
      }
      msearch_axes = []
      job_dirs = []
      opt_parser = argv_parser(options, msearch_axes, job_dirs)

      argv = ['-h'] if argv.empty?
      commits = catch(:help) { opt_parser.parse(argv) }
      return unless commits

      options[:mresult_roots] = if job_dirs.empty?
                                  searched_result_roots(commits, msearch_axes)
                                else
                                  job_dirs_result_roots(job_dirs, options)
                                end
      options
    end

    def compare(argv)
      options = parse_argv argv
      return unless options

      comparer = Comparer.new options
      comparer.compare
    end

    ## Test functions

    def test_compare_commits
      commits = %w[f5c0a122800c301eecef93275b0c5d58bb4c15d9 3a8b36f378060d20062a0918e99fae39ff077bf0]
      comparer = commits_comparer commits
      comparer.set_compare_axis_keys([COMMIT_AXIS_KEY, 'rwmode'])
              .set_use_all_stats(false)
              .set_group_by_stat(false)

      pager do
        comparer.compare
      end
    end

    def test_incomplete_run
      _rt = "#{RESULT_ROOT_DIR}/lkp-sb02/sysbench-fileio/performance-600s-100%-1HDD-ext4-64G-1024f-seqrd-sync/debian-x86_64-2015-02-07.cgz/x86_64-rhel/"
      _rts = %w[9eccca0843205f87c00404b663188b88eb248051 06e5801b8cb3fc057d88cb4dc03c0b64b2744cda]
             .map { |c| MResultRoot.new(_rt + c) }

      _rts.each do |_rt|
        puts _rt.runs
      end

      comparer = Comparer.new
      comparer.set_mresult_roots(_rts)
              .set_compare_axis_keys([COMMIT_AXIS_KEY])
              .set_use_all_stats(false)

      page do
        comparer.compare
      end
    end

    def test_compare_aim7
      _result_roots = MResultRootCollection.new(
        COMMIT_AXIS_KEY => '39a8804455fb23f09157341d3ba7db6d7ae6ee76',
        'tbox_group' => 'grantley',
        'test' => 'ram_copy'
      ).to_a
      compare_axis_keys = ['load']
      comparer = Comparer.new
      comparer.set_mresult_roots(_result_roots)
              .set_compare_axis_keys(compare_axis_keys)

      pager do
        comparer.compare
      end
    end
  end
end
