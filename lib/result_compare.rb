LKP_SRC ||= ENV['LKP_SRC'] || File.dirname(__dir__)

require 'English'
require 'gnuplot'
require 'set'
require 'term/ansicolor'
require 'yaml'
require "#{LKP_SRC}/lib/constant"
require "#{LKP_SRC}/lib/lkp_git"
require "#{LKP_SRC}/lib/plot"
require "#{LKP_SRC}/lib/programs"
require "#{LKP_SRC}/lib/result"
require "#{LKP_SRC}/lib/result_compare/collect"
require "#{LKP_SRC}/lib/result_compare/display"
require "#{LKP_SRC}/lib/result_compare/index"
require "#{LKP_SRC}/lib/result_compare/sorting"
require "#{LKP_SRC}/lib/stats"
require "#{LKP_SRC}/lib/yaml"

class ResultCompare
  ABS_WIDTH = 10
  REL_WIDTH = 10
  ERR_WIDTH = 6

  PERF_INDEX_KENREL = 'v3.14'.freeze
  PERF_INDEX_KCONFIG = 'x86_64-rhel'.freeze

  # If a monitor contains various stats with the same logical class of values and
  # hence can be compared with each other, it's a good candidate to show and sort
  # by absolute changes.
  ABS_CHANGE_STATS_RE = /^(perf-profile)/

  include Collect
  include Display
  include Index
  include Sorting

  def initialize(options)
    @opt_dimension = options[:dimension]
    @opt_field = options[:field]
    @opt_grep  = options[:grep]
    @opt_vgrep = options[:vgrep]
    @options = options[:compare_options]
    @colorful = options[:colorful]
    @opt_plot = options[:plot]
    @opt_all = options[:all]
    @opt_save_changes = options[:save_changes]
    @all_changed_stats = options[:all_changed_stats]
    @group_by_test = options[:group_by_test]
    @opt_index = options[:index]
    @size_index = options[:size_index]
    @perf_index = options[:perf_index]
    @power_index = options[:power_index]
    @latency_index = options[:latency_index]
    @all_index = options[:all_index]
    @opt_no_hide_noises = options[:no_hide_noises]

    @project = 'linux'

    @perf_indices = {}
    @base_gm = {}
    @head_gm = {}
    @nr_gm = {}

    @header_shown = {}
  end

  def run
    @dim_not_a_param = @opt_dimension =~ /^(testbox|rootfs|kconfig|.*commit|run)$/

    @changed_stats      = Hash.new { |hash, key| hash[key] = {} }
    @stat_records       = Hash.new { |hash, key| hash[key] = [] }
    @_result_root_tuple = Hash.new { |hash, key| hash[key] = [] }
    @_result_root_saved = Set.new

    @dims = {}
    @cases = {}
    @tests = Set.new
    @sum = Hash.new { |hash, key| hash[key] = 0 }
    @stddev = Hash.new { |hash, key| hash[key] = 0 }

    if @opt_all || @opt_index
      run_changed_stats
    else
      run_field
    end
  end

  private

  def run_field
    unless @opt_field
      puts 'error: no field found, please use -f/--field'
      exit 1
    end
    ARGV.each { |path| add_stats path }
    show_delta @opt_field, nil
    plot_bar @dims, @cases if @opt_plot
  end

  def save_changed_stats
    cs_file = "/tmp/cs-#{dim_name @opt_dims[0]}.vs.#{dim_name @opt_dims[1]}-#{ENV.fetch('USER', nil)}.yaml"

    save_yaml @all_changed_stats, cs_file
    puts "saved all changed stats to #{cs_file}"
    exit
  end

  def show_indexes
    show_one_index 'perf'
    show_one_index 'power'
    show_one_index 'latency'
    show_one_index 'size'
  end

  def clear_cases
    @cases.clear
    @sum.clear
    @stddev.clear
  end

  def show_stats_by_test(stats)
    @tests.each do |key|
      show_test_group key

      stats.each do |stat|
        show_one_stat stat
        show_delta stat, key
        call_mmplot if @opt_plot
        clear_cases
      end

      puts unless @tests.empty?
    end
  end

  def show_stats(stats)
    stats.each do |stat|
      show_one_stat stat
      show_delta stat, nil
      call_mmplot if @opt_plot
      puts unless @cases.empty?
      clear_cases
    end
  end

  def run_changed_stats
    setup_project
    setup_dims
    setup_result_root_hash
    setup_changed_stats

    save_changed_stats if @opt_save_changes

    if @opt_index
      show_indexes
      exit unless @opt_all
      puts
      stats = @changed_stats.keys
    else
      stats = @stat_records.keys
      sort_stats(stats)
    end

    if @group_by_test
      show_stats_by_test stats
    else
      show_stats stats
    end
  end

  def dim_name(dim)
    case @opt_dimension
    when 'commit', /_commit$/
      tag = Git.open(project: @project, working_dir: GIT_WORK_TREE).gcommit(dim).tag if Dir.exist?(GIT_WORK_TREE)
      tag || dim[0..(REL_WIDTH + ABS_WIDTH + ERR_WIDTH)]
    else
      dim
    end
  end
end
