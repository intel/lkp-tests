LKP_SRC ||= ENV['LKP_SRC'] || File.dirname(__dir__)

require 'optparse'
require 'set'
require "#{LKP_SRC}/lib/axis"
require "#{LKP_SRC}/lib/common"
require "#{LKP_SRC}/lib/compare/builders"
require "#{LKP_SRC}/lib/compare/cli"
require "#{LKP_SRC}/lib/compare/display"
require "#{LKP_SRC}/lib/compare/sorting"
require "#{LKP_SRC}/lib/compare/stat_calc"
require "#{LKP_SRC}/lib/constant"
require "#{LKP_SRC}/lib/enumerator"
require "#{LKP_SRC}/lib/log"
require "#{LKP_SRC}/lib/programs"
require "#{LKP_SRC}/lib/result_root"
require "#{LKP_SRC}/lib/stats"

class AxesGrouper
  include Property

  prop_with :group_axis_keys, :axes_data, :ignore_common_axes, :compare_runs

  private

  def calc_common_axes(axes)
    as = deepcopy(axes)
    group_axis_keys.each { |k| as.delete k }
    as
  end

  public

  def group
    map = {}
    if @compare_runs.to_a.many?
      @compare_runs.size.times do
        as = {}
        map[as] ||= AxesGroup.new self, as, 'compare_runs' => @compare_runs
        map[as].add_axes_datum @axes_data.first
      end
    else
      @axes_data.each do |d|
        as = @ignore_common_axes ? {} : calc_common_axes(d.axes)
        as.freeze
        map[as] ||= AxesGroup.new self, as
        map[as].add_axes_datum d
      end
    end
    map.values
  end

  def global_common_axes
    as = deepcopy(@axes_data.first.axes)
    @axes_data.drop(1).each do |ad|
      ad_as = ad.axes
      as.select! { |k, v| v && v == ad_as[k] }
    end

    as
  end
end

class AxesGroup
  prop_with :axes, :axes_data

  def initialize(grouper, common_axes, options = {})
    @grouper = grouper
    @axes = common_axes
    @axes_data = []
    @compare_runs = options['compare_runs'] || []
  end

  def add_axes_datum(datum)
    @axes_data << datum
  end

  def group_axeses
    if @compare_runs.empty?
      group_axis_keys = @grouper.group_axis_keys
      @axes_data.map do |d|
        d.axes.select { |k, _v| group_axis_keys.index k }
      end
    else
      @compare_runs.map { |r| { 'runs' => r.to_s } }
    end
  end
end

def commits_to_string(commits)
  commits.map(&:to_s)
end

module Compare
  ABS_WIDTH = 10
  REL_WIDTH = 10
  ERR_WIDTH = 6

  # How many components in the stat sort key
  STAT_SORT_KEY_NUMBER = {
    'perf-profile' => 2
  }.freeze

  STAT_ABSOLUTE_CHANGES = [
    /^perf-profile/,
    /%$/
  ].freeze

  STAT_KEY = :stat_key
  FAILURE = :failure
  GROUP = :group
  VALUES = :values
  RUNS = :runs

  STAT_BASE = :stat_base
  AVGS = :avgs
  MIN = :min
  MAX = :max
  STDDEVS = :stddevs
  FAILS = :fails
  CHANGES = :changes
  ABS_CHANGES = :abs_changes

  RUNS_STAT_KEY = 'runs'.freeze
  COMPLETE_RUNS_STAT_KEY = 'runs.complete'.freeze
  RUNS_STAT_KEYS = [RUNS_STAT_KEY, COMPLETE_RUNS_STAT_KEY].freeze

  class Comparer
    include Property

    # following properties are parameters for compare
    prop_reader :stat_calc_funcs
    prop_with :mresult_roots, :compare_axis_keys, :compare_different_rts, :compare_runs,
              :sort_mresult_roots, :dedup_mresult_roots,
              :use_all_stat_keys, :use_stat_keys,
              :use_testcase_stat_keys, :include_stat_keys,
              :include_all_failure_stat_keys, :filter_stat_keys,
              :filter_testcase_stat_keys, :filter_kpi_stat_keys,
              :filter_kpi_stat_strict_keys,
              :exclude_stat_keys, :exclude_result_roots,
              :allowed_stat,
              :gap, :more_stats, :perf_profile_threshold,
              :group_by_stat, :show_empty_group, :compact_show,
              :sort_by_group

    private

    def initialize(params = nil)
      @compare_different_rts = false
      @compare_runs = []
      @show_empty_group = false
      @sort_mresult_roots = true
      @dedup_mresult_roots = true
      @gap = nil
      @allowed_stat = nil
      @exclude_result_roots = nil
      @perf_profile_threshold = 5
      apply_params params
      @stat_calc_funcs = [Compare.method(:calc_stat_change)]
    end

    # Convert string to hash:
    # "commit/1,2,3" => { commit => [1, 2, 3] }
    def convert_exclude_result_roots
      return if @exclude_result_roots.to_s.empty?

      arr = @exclude_result_roots.split('/')
      return { arr[0] => arr[1].split(',').delete_if(&:empty?) } if arr.size == 2 && Git.sha1_40?(arr[0]) && arr[1] =~ /[0-9,]+/

      log_error "invalid exclude_result_roots #{@exclude_result_roots}, should be '<commit_sha_40>/<num_1>,<num_2>'"
      nil
    end

    public

    def apply_params(params)
      set_prop(*params.flatten) if params
      self
    end

    def do_sort_mresult_roots
      mrts = []
      @mresult_roots.each do |_rt|
        if !_rt.respond_to?(:path)
          # class MMResultRoot
          mrts << _rt
        elsif File.exist?(_rt.path) # rubocop:disable Lint/DuplicateBranch
          # class NMResultRoot
          mrts << _rt
        elsif ENV['LKP_VERBOSE']
          log_warn "#{_rt.path} not exist"
        end
      end

      return [] if mrts.empty?

      if sort_mresult_roots
        skeys = @compare_axis_keys.map do |k|
          git = axis_key_git(k)
          [k, git] if git
        end

        skeys.compact!
        unless skeys.empty?
          keys_values = skeys.map do |k, git|
            values = mrts.map { |_rt| _rt.axes[k] }
            values.compact!
            values.uniq!
            [k, commits_to_string(git.sort_commits(values))]
          end

          mrts.sort_by! do |_rt|
            axes = _rt.axes
            keys_values.map do |k, values|
              values.index(axes[k]) || -1
            end
          end
        end
      end
      mrts
    end

    def compare_groups
      mrts = do_sort_mresult_roots
      return [] if mrts.empty?

      mrts.uniq! if dedup_mresult_roots
      grouper = AxesGrouper.new
      groups = grouper.set_axes_data(mrts)
                      .set_compare_runs(@compare_runs)
                      .set_ignore_common_axes(@compare_different_rts)
                      .set_group_axis_keys(@compare_axis_keys)
                      .group

      groups.filter_map do |g|
        next if g.axes_data.size < 2

        Group.new self, g.axes, g.group_axeses, g.axes_data,
                  'compare_runs' => @compare_runs,
                  'allowed_stat' => @allowed_stat,
                  'exclude_result_roots' => convert_exclude_result_roots
      end
    end

    def global_common_axes
      grouper = AxesGrouper.new
      grouper.set_axes_data(@mresult_roots)
             .global_common_axes
    end

    # stat calc func is a function object with signature:
    # stat -> <ignored>
    def add_stat_calc_funcs(*calcs)
      @stat_calc_funcs += calcs
    end

    def each_changed_stat(&b)
      return enum_for(__method__) unless block_given?

      compare_groups.each do |g|
        g.each_changed_stat(&b)
      end
    end

    def do_compare
      compare_groups.map do |g|
        stat_enum = g.each_changed_stat
        begin
          stat_enum = Compare.sort_stats stat_enum
          GroupResult.new g, stat_enum
        rescue StandardError => e
          log_error e
          nil
        end
      end
    end

    def show_compare_result(compare_result)
      if group_by_stat
        Compare.show_by_stats compare_result
      else
        Compare.show_by_group compare_result
      end
    end

    # - select _result_roots: set_mresult_roots
    # - set compare axis: set_compare_axis
    # - get compare result: do_compare
    #   - group the result roots: compare_groups
    #   - calc changed stats keys: Group::calc_changed_stats
    #   - calc changes: in Group::each_changed_stat
    # - show compare result: show_compare_result
    def compare
      result = do_compare
      result = Compare.sort_group result if sort_by_group
      show_compare_result result
    end

    def to_data
      {
        compare_axis_keys: @compare_axis_keys,
        use_all_stat_keys: @use_all_stat_keys,
        use_stat_keys: @use_stat_keys,
        use_testcase_stat_keys: @use_testcase_stat_keys,
        include_stat_keys: @include_stat_keys,
        include_all_failure_stat_keys: @include_all_failure_stat_keys,
        filter_stat_keys: @filter_stat_keys,
        filter_testcase_stat_keys: @filter_testcase_stat_keys,
        filter_kpi_stat_keys: @filter_kpi_stat_keys,
        filter_kpi_stat_strict_keys: @filter_kpi_stat_strict_keys,
        group_by_stat: @group_by_stat,
        show_empty_group: @show_empty_group,
        compact_show: @compact_show,
        sort_by_group: @sort_by_group
      }
    end

    class << self
      def from_data(data)
        new data
      end
    end
  end

  class Group
    prop_reader :mresult_roots, :axes, :compare_axeses, :comparer

    private

    def initialize(comparer, axes, compare_axeses, mresult_roots, options = {})
      @comparer = comparer
      @axes = axes
      @mresult_roots = mresult_roots
      @compare_axeses = compare_axeses
      @compare_runs = options['compare_runs'] || []
      @allowed_stat = options['allowed_stat'] || ''
      @exclude_result_roots = options['exclude_result_roots'] || {}
    end

    public

    def each_run_matrixes(run)
      file = File.join(mresult_roots.first.mresult_root_path, run.to_s, 'matrix.json')
      content = if File.exist?(file)
                  File.read(file)
                elsif File.exist?("#{file}.gz")
                  Zlib::GzipReader.open("#{file}.gz").read
                else
                  ''
                end
      YAML.load(content)
    rescue StandardError
      {}
    end

    def update_matrix(mresult_root)
      matrix = mresult_root.matrix
      commit = File.basename(mresult_root.mresult_root_path)
      return matrix unless @exclude_result_roots[commit]

      @exclude_result_roots[commit].each do |i|
        stats_path = File.join(mresult_root.mresult_root_path, i, 'stats.json')
        stats = try_load_json(stats_path)
        next unless stats

        stats.each do |k, v|
          mv = matrix[k]
          matrix[k].delete_at(mv.index(v)) if mv.is_a?(Array) && mv.index(v)
        end

        matrix['stats_source'].delete_at(matrix['stats_source'].index(stats_path))
      end

      matrix
    end

    def matrixes
      if @exclude_result_roots.empty?
        mresult_roots.map { |_rt| _rt.matrix.freeze }
      else
        mresult_roots.map { |_rt| update_matrix(_rt).freeze }
      end
    end

    def complete_matrixes(ms = nil)
      ms ||= matrixes

      mresult_roots.zip(ms).map do |_rt, m|
        _rt.complete_matrix m
      end
    end

    def runs(ms = nil)
      ms ||= matrixes
      ms.map { |m| matrix_cols m }
    end

    def complete_runs(cms = nil)
      cms ||= complete_matrixes
      cms.map { |m| matrix_cols m }
    end

    def all_stat_keys
      stat_keys = []

      matrixes.each do |m|
        stat_keys |= m.keys
      end

      stat_keys.delete 'stats_source'
      stat_keys
    end

    def _calc_changed_stat_keys(matrixes_in)
      matrixes_in ||= matrixes
      changed_stat_keys = []
      ms = deepcopy(matrixes_in)
      m0 = ms[0]

      options = {
        'gap' => @comparer.gap,
        'more' => @comparer.more_stats,
        'perf-profile' => @comparer.perf_profile_threshold
      }
      options["force_#{@allowed_stat}"] = true unless @allowed_stat.empty?

      ms.drop(1).each do |m|
        changes = _get_changed_stats(m, m0, options)
        changed_stat_keys |= changes.keys if changes
      end

      changed_stat_keys
    end

    def do_filter_stat_keys(stats, filters)
      filters.map do |sre|
        begin
          re = Regexp.new(sre)
        rescue RegexpError
          re = Regexp.new(Regexp.escape(sre))
        end

        stats.select { |stat_key| re.match stat_key }
      end.flatten
    end

    def include_stat_keys
      stat_key_res = @comparer.include_stat_keys
      return [] unless stat_key_res

      do_filter_stat_keys all_stat_keys, stat_key_res
    end

    def filter_stat_keys(stats)
      filters = @comparer.filter_stat_keys
      return stats unless filters && !filter.empty?

      do_filter_stat_keys stats, filters
    end

    def exclude_stat_keys(stats)
      excludes = @comparer.exclude_stat_keys
      return stats unless excludes && !excludes.empty?

      excludes.each do |sre|
        re = Regexp.new(sre)
        stats.reject! { |stat_key| re.match stat_key }
      end

      stats
    end

    def include_all_failure_stat_keys
      return [] unless @comparer.include_all_failure_stat_keys

      all_stat_keys.select { |stat_key| StatClassifier.function_stat?(stat_key) }
    end

    def do_filter_testcase_stat_keys(stats)
      stats.select do |k|
        base, _, remainder = k.partition('.')
        LKP::Programs.all_tests_set.include?(base) && !remainder.start_with?('time.')
      end
    end

    def testcase_stat_keys
      do_filter_testcase_stat_keys all_stat_keys
    end

    def filter_testcase_stat_keys(stats)
      do_filter_testcase_stat_keys stats
    end

    def filter_kpi_stat_keys(stats, matrixes_in)
      stats.select do |k|
        StatClassifier.kpi_stat?(k, axes, matrixes_in.map { |m| m[k] })
      end
    end

    def filter_kpi_stat_strict_keys(stats, matrixes_in)
      stats.select do |k|
        strict_kpi_stat?(k, axes, matrixes_in.map { |m| m[k] })
      end
    end

    def calc_changed_stat_keys(matrixes_in)
      stat_keys = if @comparer.use_all_stat_keys
                    all_stat_keys
                  elsif @comparer.use_stat_keys
                    @comparer.use_stat_keys
                  elsif @comparer.use_testcase_stat_keys
                    testcase_stat_keys
                  else
                    _calc_changed_stat_keys(matrixes_in)
                  end
      stat_keys |= include_stat_keys
      stat_keys |= include_all_failure_stat_keys
      stat_keys = filter_stat_keys stat_keys
      stat_keys = filter_testcase_stat_keys stat_keys if @comparer.filter_testcase_stat_keys
      stat_keys = filter_kpi_stat_keys stat_keys, matrixes_in if @comparer.filter_kpi_stat_keys
      stat_keys = filter_kpi_stat_strict_keys stat_keys, matrixes_in if @comparer.filter_kpi_stat_strict_keys
      exclude_stat_keys stat_keys
    end

    def changed_stat_keys(matrixes_in = nil)
      @changed_stat_keys ||= calc_changed_stat_keys(matrixes_in)
    end

    def each_changed_stat
      return enum_for(__method__) unless block_given?

      calc_funcs = @comparer.stat_calc_funcs

      if @compare_runs.empty?
        ms = matrixes
        cms = complete_matrixes ms
        aruns = runs ms
        cruns = complete_runs cms
      else
        ms = @compare_runs.map { |run| each_run_matrixes(run) }
        cms = ms
        aruns = 1
        cruns = 1
      end

      changed_stat_keys(ms).each do |stat_key|
        failure = StatClassifier.function_stat?(stat_key)
        tms = failure ? ms : cms
        truns = failure ? aruns : cruns
        stat = {
          STAT_KEY => stat_key,
          FAILURE => failure,
          GROUP => self,
          VALUES => tms.map { |m| m[stat_key] },
          RUNS => truns
        }

        calc_funcs.each do |calc_func|
          calc_func.call(stat)
        end

        yield stat
      end
    rescue StandardError
      log_warn "Error while comparing: #{mresult_roots.join ' '}"
      raise
    end

    def to_data
      {
        comparer: @comparer.to_data,
        axes: @axes,
        mresult_roots: @mresult_roots.map(&:to_data),
        compare_axeses: @compare_axeses
      }
    end

    class << self
      def from_data(data)
        comparer = Comparer.from_data data[:comparer]

        _rts = data[:mresult_roots].map do |_rtd|
          NMResultRoot.from_data _rtd
        end

        comparer.set_mresult_roots _rts
        new comparer, data[:axes], data[:compare_axeses], _rts
      end
    end
  end

  class GroupResult
    def initialize(group, stat_enum)
      @group = group
      @stat_enum = stat_enum
    end

    prop_reader :group, :stat_enum

    def axes
      @group.axes
    end

    def axes_string(sep1 = '-', sep2 = '=')
      common_axes.map do |k, v|
        "#{k}#{sep2}#{v}"
      end.join sep1
    end

    def axes_value_string(sep = '-')
      common_axes.values.join sep
    end

    def compare_axeses
      @group.compare_axeses
    end

    def matrix_exporter
      MatrixExporter.new self
    end

    def score
      stat_enum.map do |s|
        s[CHANGES].map(&:abs).max || 0
      end.max || 0
    end

    def stats
      stat_enum.map do |s|
        s[STAT_KEY]
      end
    end

    def show
      Compare.show_group @group, @stat_enum
    end

    def to_data
      {
        group: @group.to_data,
        stats: Compare.stats_to_data(@stat_enum.to_a)
      }
    end

    class << self
      def from_data(data)
        group = Group.from_data(data[:group])
        stats = Compare.stats_from_data(data[:stats], group)
        GroupResult.new group, stats.each
      end
    end
  end

  class GroupResult
    class MatrixExporter
      include Property

      prop_with :data_types, :data_type, :include_axes, :axes_as_num,
                :axis_prefix, :sort, :sort_stat_key,
                :include_runs, :data_type_in_key, :group_result
      def initialize(group_result = nil)
        @group_result = group_result
        @data_types = [AVGS]
        @axes_as_num = true
        @axis_prefix = ''
        @sort = true
        @data_type_in_key = false
      end

      def data_type
        @data_types.first
      end

      def apply_data_type(dt)
        @data_types[0] = dt
        self
      end

      def matrix
        m = {}
        @group_result.stat_enum.each do |stat|
          stat_key = stat[STAT_KEY]
          if @data_types.size == 1 && !@data_type_in_key
            m[stat_key] = stat[@data_types.first]
          else
            @data_types.each do |dt|
              key = GroupResult::MatrixExporter.key_with_data_type(stat_key, dt)
              m[key] = stat[dt]
            end
          end
        end

        if @include_runs
          g = @group_result.group
          m[RUNS_STAT_KEY] = g.runs
          m[COMPLETE_RUNS_STAT_KEY] = g.complete_runs
        end
        m
      end

      def matrix_with_axes
        cas = @group_result.compare_axeses
        cas = cas.map { |as| Compare.axes_format as }
        cas_keys = cas[0].keys
        if @sort
          sort_key = @sort_stat_key ||
                     (@axis_prefix + cas_keys[0])
        end

        axis_converter = lambda { |axis_key|
          if @axes_as_num && (@axes_as_num == true ||
                  @axes_as_num.index(axis_key))
            method(:string_to_num)
          else
            ->(x) { x }
          end
        }

        m = {}
        cas_keys.each do |axis_key|
          conv = axis_converter.call(axis_key)
          m[@axis_prefix + axis_key] = cas.map do |as|
            conv.call(as[axis_key])
          end
        end

        m.merge!(matrix)
        m = sort_matrix(m, sort_key) if @sort
        m
      end

      def call
        if @include_axes
          matrix_with_axes
        else
          matrix
        end
      end

      class << self
        def key_with_data_type(key, data_type)
          "#{key}.#{data_type}"
        end
      end
    end
  end

  extend StatCalc
  extend Sorting
  extend Display
  extend Builders
  extend Cli
end
