require 'spec_helper'
require 'json'
require 'tmpdir'
require 'yaml'

describe 'ResultCompare' do
  before(:context) do
    require 'matrix'
  rescue LoadError
    # gnuplot requires it, but Ruby 3.1 only bundles the gem and the Gemfile omits it
    $LOADED_FEATURES << 'matrix.rb'
  ensure
    require "#{LKP_SRC}/lib/result_compare"
  end

  let(:tmp) { Dir.mktmpdir }
  let(:extra_options) { {} }
  let(:options) { { dimension: 'commit', field: 'vmstat.x', grep: [], vgrep: [], compare_options: {} }.merge(extra_options) }
  let(:compare) { ResultCompare.new(options) }

  after { FileUtils.remove_entry(tmp) }

  describe '#run' do
    let(:calls) { [] }

    before do
      %i[setup_project setup_dims setup_result_root_hash setup_changed_stats call_mmplot].each do |name|
        allow(compare).to receive(name) { calls << name }
      end

      allow(compare).to receive(:show_one_stat) { |stat| calls << [:show_one_stat, stat] }
      allow(compare).to receive(:show_delta) { |stat, key| calls << [:show_delta, stat, key] }
      allow(compare).to receive(:show_test_group) { |key| calls << [:show_test_group, key] }
      allow(compare).to receive(:show_one_index) { |type| calls << [:show_one_index, type] }
      allow(compare).to receive(:sort_stats) { |stats| calls << [:sort_stats, stats.dup] }
      allow(compare).to receive(:add_stats) { |path| calls << [:add_stats, path] }
      allow(compare).to receive(:save_yaml) { |_object, file| calls << [:save_yaml, file] }
      allow(compare).to receive(:plot_bar) { calls << :plot_bar }
    end

    def record_changed_stats(*stats)
      allow(compare).to receive(:setup_changed_stats) do
        calls << :setup_changed_stats
        stats.each { |stat| compare.instance_variable_get(:@stat_records)[stat] << {} }
      end
    end

    context 'without all or index' do
      before { stub_const('ARGV', %w[rt1 rt2]) }

      context 'without a field' do
        let(:extra_options) { { field: nil } }

        it 'asks for a field' do
          expect { compare.run }.to raise_error(SystemExit).and output(/no field found/).to_stdout
          expect(calls).to be_empty
        end
      end

      it 'adds the stats of every result root and shows the delta of the field' do
        compare.run

        expect(calls).to eq [[:add_stats, 'rt1'], [:add_stats, 'rt2'], [:show_delta, 'vmstat.x', nil]]
      end

      context 'with plot' do
        let(:extra_options) { { plot: true } }

        it 'plots the bars' do
          compare.run

          expect(calls.last).to eq :plot_bar
        end
      end
    end

    context 'with all' do
      let(:extra_options) { { all: true } }

      before { record_changed_stats('a.x', 'b.y') }

      it 'collects the changed stats, sorts them and shows every one' do
        compare.run

        expect(calls).to eq [:setup_project, :setup_dims, :setup_result_root_hash, :setup_changed_stats,
                             [:sort_stats, %w[a.x b.y]],
                             [:show_one_stat, 'a.x'], [:show_delta, 'a.x', nil],
                             [:show_one_stat, 'b.y'], [:show_delta, 'b.y', nil]]
      end

      context 'with plot' do
        let(:extra_options) { { all: true, plot: true } }

        it 'plots every stat' do
          compare.run

          expect(calls.count(:call_mmplot)).to eq 2
        end
      end
    end

    context 'with all and group by test' do
      let(:extra_options) { { all: true, group_by_test: true } }

      before do
        allow(compare).to receive(:setup_changed_stats) do
          compare.instance_variable_get(:@tests).merge(%w[t1 t2])
          compare.instance_variable_get(:@stat_records)['a.x'] << {}
        end
      end

      it 'shows every stat for every test' do
        expect { compare.run }.to output("\n\n").to_stdout

        expect(calls.drop(4)).to eq [[:show_test_group, 't1'], [:show_one_stat, 'a.x'], [:show_delta, 'a.x', 't1'],
                                     [:show_test_group, 't2'], [:show_one_stat, 'a.x'], [:show_delta, 'a.x', 't2']]
      end
    end

    context 'with index' do
      let(:extra_options) { { index: true } }

      it 'shows the four indexes and exits' do
        expect { compare.run }.to raise_error(SystemExit)

        expect(calls.grep(Array)).to eq [[:show_one_index, 'perf'], [:show_one_index, 'power'],
                                         [:show_one_index, 'latency'], [:show_one_index, 'size']]
      end

      context 'with all' do
        let(:extra_options) { { index: true, all: true } }

        it 'goes on to the changed stats' do
          compare.instance_variable_set(:@changed_stats, Hash.new { |hash, key| hash[key] = {} })
          allow(compare).to receive(:setup_changed_stats) { compare.instance_variable_get(:@changed_stats)['c.z'] = {} }

          expect { compare.run }.to output("\n").to_stdout

          expect(calls.last(2)).to eq [[:show_one_stat, 'c.z'], [:show_delta, 'c.z', nil]]
        end
      end
    end

    context 'with save changes' do
      let(:extra_options) { { all: true, save_changes: true } }

      before do
        allow(compare).to receive(:setup_dims) { compare.instance_variable_set(:@opt_dims, %w[old new]) }
        allow(compare).to receive(:dim_name) { |dim| dim }
      end

      it 'saves the changed stats and exits' do
        expect { compare.run }.to raise_error(SystemExit).and output(/saved all changed stats to \/tmp\/cs-old.vs.new-/).to_stdout

        expect(calls.last.first).to eq :save_yaml
      end
    end
  end

  describe '#add_stats' do
    def dim_not_a_param
      true
    end

    def params
      { 'fs' => %w[ext4 xfs] }
    end

    def fake_result_path
      params_file = "#{tmp}/params.yaml"
      Class.new(Hash) do
        define_method(:parse_result_root) do |path, is_local_run: false|
          parts = path.split('/')
          merge!('testcase' => 'aim7', 'commit' => parts[-2], 'path_params' => parts[-3])
          !path.include?('unparsable') && is_local_run != :never
        end

        define_method(:_result_root) { "/rt/#{self['path_params']}/#{self['commit']}" }
        define_method(:params_file) { params_file }
      end
    end

    def write_stats(dir, name, stats)
      FileUtils.mkdir_p("#{tmp}/#{dir}")
      File.write("#{tmp}/#{dir}/#{name}", JSON.generate(stats))
      "#{tmp}/#{dir}"
    end

    before do
      File.write("#{tmp}/params.yaml", YAML.dump(params))
      allow(ResultPath).to receive(:new) { fake_result_path.new }
      allow(compare).to receive(:dim_name) { |dim| dim }
      compare.instance_variable_set(:@dim_not_a_param, dim_not_a_param)
      compare.instance_variable_set(:@dims, {})
      compare.instance_variable_set(:@cases, {})
    end

    def cases
      compare.instance_variable_get(:@cases)
    end

    context 'with the commit dimension' do
      it 'collects the values of the result roots of every commit under the first one' do
        compare.send(:add_stats, write_stats('p/c1/0', 'stats.json', 'vmstat.x' => 5))
        compare.send(:add_stats, write_stats('p/c2/0', 'stats.json', 'vmstat.x' => 7))

        expect(cases).to eq('/rt/p/c1' => { 'c1' => [5], 'c2' => [7] })
        expect(compare.instance_variable_get(:@dims)).to eq('c1' => 'c1', 'c2' => 'c2')
      end

      it 'reads the matrix of a directory that is not a run' do
        compare.send(:add_stats, write_stats('p/c1/matrix', 'matrix.json', 'vmstat.x' => [1, 3]))

        expect(cases).to eq('/rt/p/c1' => { 'c1' => [1, 3] })
      end

      it 'counts a missing field as zeros' do
        compare.send(:add_stats, write_stats('p/c1/0', 'stats.json', 'vmstat.y' => 1))

        expect(cases).to eq('/rt/p/c1' => { 'c1' => [0] })
      end

      it 'returns nil without a stats file' do
        FileUtils.mkdir_p("#{tmp}/p/c1/0")

        expect(compare.send(:add_stats, "#{tmp}/p/c1/0")).to be_nil
        expect(cases).to be_empty
      end

      it 'returns nil for a path that is not a result root' do
        dir = write_stats('unparsable/c1/0', 'stats.json', 'vmstat.x' => 5)

        expect(compare.send(:add_stats, dir)).to be_nil
        expect(cases).to be_empty
      end

      context 'with a grep pattern' do
        let(:extra_options) { { grep: [/c2/] } }

        it 'skips a path that does not match it' do
          expect(compare.send(:add_stats, write_stats('p/c1/0', 'stats.json', 'vmstat.x' => 5))).to be false
          expect(cases).to be_empty
        end
      end

      context 'with an inverted grep pattern' do
        let(:extra_options) { { vgrep: [/c1/] } }

        it 'skips a path that matches it' do
          expect(compare.send(:add_stats, write_stats('p/c1/0', 'stats.json', 'vmstat.x' => 5))).to be false
        end
      end

      it 'keeps the values of a result root added twice for the same commit' do
        compare.send(:add_stats, write_stats('p/c1/0', 'stats.json', 'vmstat.x' => 5))
        compare.send(:add_stats, write_stats('p/c1/1', 'stats.json', 'vmstat.x' => 6))

        expect(cases).to eq('/rt/p/c1' => { 'c1' => [6] })
      end
    end

    context 'with a dimension that is a test parameter' do
      def dim_not_a_param
        false
      end

      let(:extra_options) { { dimension: 'fs' } }

      it 'cuts the parameter out of the path params' do
        compare.send(:add_stats, write_stats('ext4-100/c1/0', 'stats.json', 'vmstat.x' => 5))
        compare.send(:add_stats, write_stats('xfs-100/c1/0', 'stats.json', 'vmstat.x' => 7))

        expect(cases).to eq('/rt/ext4100/c1' => { 'ext4' => [5], 'xfs' => [7] })
        expect(compare.instance_variable_get(:@dims).keys).to eq %w[ext4 xfs]
      end

      context 'when the testcase has no such parameter' do
        def params
          { 'other' => ['x'] }
        end

        it 'returns nil' do
          expect(compare.send(:add_stats, write_stats('ext4-100/c1/0', 'stats.json', 'vmstat.x' => 5))).to be_nil
        end
      end
    end
  end
end
