module Compare
  module Builders
    ## Helper functions

    def commits_comparer(commits, params = nil)
      git = axis_key_git COMMIT_AXIS_KEY
      commits = git.sort_commits commits
      _result_roots = commits.map do |c|
        MResultRootCollection.new(COMMIT_AXIS_KEY => c.to_s).to_a
      end.flatten
      compare_axis_keys = [COMMIT_AXIS_KEY]
      comparer = Comparer.new
      comparer.set_mresult_roots(_result_roots)
              .set_sort_mresult_roots(false)
              .set_compare_axis_keys(compare_axis_keys)
              .apply_params(params)
    end

    def compare_commits(commits, params = nil)
      comparer = commits_comparer commits, params
      comparer.compare
    end

    def ncommits_comparer(commits, params = nil)
      git = axis_key_git COMMIT_AXIS_KEY
      commits = git.sort_commits commits
      _rts = commits.map do |c|
        NMResultRootCollection.new(COMMIT_AXIS_KEY => c.to_s).to_a
      end.flatten
      compare_axis_keys = [COMMIT_AXIS_KEY]
      comparer = Comparer.new
      comparer.set_mresult_roots(_rts)
              .set_sort_mresult_roots(false)
              .set_compare_axis_keys(compare_axis_keys)
              .apply_params(params)
    end

    def ncompare_commits(commits, params = nil)
      comparer = ncommits_comparer commits, params
      comparer.compare
    end

    def perf_comparer(commits, strict: false)
      ignored_testcases = Set.new %w[xfstests pts]
      git = axis_key_git COMMIT_AXIS_KEY
      commits = git.sort_commits commits
      _rts = commits.map do |c|
        DataStore::Collection.new(MResultRootTableSet.instance.linux_perf_table, 'commit' => c.to_s).to_a
      end.flatten

      _rts.select! do |_rt|
        axes = _rt.axes
        testcase = axes[TESTCASE_AXIS_KEY]
        next false if ignored_testcases.member?(testcase)

        tbox = axes[TBOX_GROUP_AXIS_KEY]
        next false if tbox.start_with? 'vm-'

        true
      end

      compare_axis_keys = [COMMIT_AXIS_KEY]
      comparer = Comparer.new
      comparer.set_mresult_roots(_rts)
              .set_sort_mresult_roots(false)
              .set_compare_axis_keys(compare_axis_keys)
              .set_sort_by_group(true)
              .set_compact_show(true)
      if strict
        comparer.set_filter_kpi_stat_strict_keys(true)
      else
        comparer.set_filter_kpi_stat_keys(true)
      end
    end

    def perf_compare(commits)
      comparer = perf_comparer commits
      comparer.compare
    end
  end
end
