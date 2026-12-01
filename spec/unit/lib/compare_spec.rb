require 'spec_helper'
require 'tmpdir'
require "#{LKP_SRC}/lib/compare"

describe Compare do
  describe '.show_group_header' do
    let(:root) { Struct.new(:axes) }
    let(:group) { Struct.new(:axes, :compare_axeses, :mresult_roots) }
    let(:rule) { '=' * 89 }

    it 'shows the common axes, the compared axes and one column per compared axes' do
      compared = [{ 'kconfig' => 'x86_64-rhel' }, { 'kconfig' => 'x86_64-rhel-9' }]
      header = group.new({ 'testcase' => 'aim7', 'tbox_group' => 'lkp-a' }, compared, [])

      expect { described_class.show_group_header(header) }.to output(<<~OUT).to_stdout
        #{rule}
        testcase/tbox_group:
          aim7/lkp-a

        kconfig:#{' '}
          x86_64-rhel
          x86_64-rhel-9

             x86_64-rhel               x86_64-rhel-9#{' '}
        ---------------- ---------------------------#{' '}
      OUT
    end

    it 'shows one column for a single compared axes' do
      header = group.new({ 'testcase' => 'aim7' }, [{ 'kconfig' => 'x86_64-rhel' }], [])

      expect { described_class.show_group_header(header) }.to output(<<~OUT).to_stdout
        #{rule}
        testcase:
          aim7

        kconfig:#{' '}
          x86_64-rhel

             x86_64-rhel#{' '}
        ----------------#{' '}
      OUT
    end

    it 'shows the axes of every result root without common axes' do
      compared = [{ 'tbox_group' => 'a' }, { 'tbox_group' => 'b' }, { 'tbox_group' => 'c' }]
      roots = [root.new({ 'testcase' => 't1', 'run' => '1' }), root.new({ 'testcase' => 't2', 'run' => '2' })]
      header = group.new({}, compared, roots)

      expect { described_class.show_group_header(header) }.to output(<<~OUT).to_stdout
        #{rule}
        testcase/run:
          t1/1

        testcase/run:
          t2/2

        tbox_group:#{' '}
          a
          b
          c

                       a                           b                           c#{' '}
        ---------------- --------------------------- ---------------------------#{' '}
      OUT
    end

    it 'cuts the column titles to the width of the column' do
      compared = [{ 'a' => '0123456789abcdef0123456789', 'b' => 'x' },
                  { 'a' => 'abcdefghijklmnopqrstuvwxyz0123456789abcdefghij', 'b' => 'y' }]
      header = group.new({ 'testcase' => 'aim7' }, compared, [])

      expect { described_class.show_group_header(header) }.to output(<<~OUT).to_stdout
        #{rule}
        testcase:
          aim7

        a/b:#{' '}
          0123456789abcdef0123456789/x
          abcdefghijklmnopqrstuvwxyz0123456789abcdefghij/y

        0123456789abcdef abcdefghijklmnopqrstuvwxyz0#{' '}
        ---------------- ---------------------------#{' '}
      OUT
    end
  end

  describe '.parse_argv' do
    let(:collection) do
      Struct.new(:axes) do
        def to_a
          [axes]
        end
      end
    end

    before do
      allow(NMResultRootCollection).to receive(:new) { |axes| collection.new(axes) }
      allow(described_class).to receive(:axes_gcommit) { |axes| axes }
    end

    it 'prints the usage and returns nil for no arguments' do
      expect(described_class.parse_argv([])).to be_nil
    end

    it 'prints the usage and returns nil for --help' do
      expect { described_class.parse_argv(['--help']) }.to output(/Usage: ncompare/).to_stdout
    end

    it 'compares the commits as the axis keys by default' do
      options = described_class.parse_argv(%w[c1 c2])

      expect(options).to eq(compare_axis_keys: ['commit'], mresult_roots: [{ 'commit' => 'c1' }, { 'commit' => 'c2' }])
    end

    it 'takes the compare axis keys from -c' do
      options = described_class.parse_argv(%w[-c commit,rwmode c1])

      expect(options[:compare_axis_keys]).to eq %w[commit rwmode]
    end

    it 'searches the axes given by -s instead of the commits' do
      options = described_class.parse_argv(['-s', 'commit=c1/testcase=aim7', '-s', 'commit=c2/testcase=aim7', 'ignored'])

      expect(options[:mresult_roots]).to eq [{ 'commit' => 'c1', 'testcase' => 'aim7' },
                                             { 'commit' => 'c2', 'testcase' => 'aim7' }]
      expect(options).not_to include(:compare_different_rts)
    end

    it 'overrides the previous axes with -o' do
      options = described_class.parse_argv(['-s', 'commit=c1/testcase=aim7', '-o', 'commit=c2'])

      expect(options[:mresult_roots]).to eq [{ 'commit' => 'c1', 'testcase' => 'aim7' },
                                             { 'commit' => 'c2', 'testcase' => 'aim7' }]
    end

    it 'compares different result roots when -o gives several axes' do
      options = described_class.parse_argv(['-s', 'commit=c1', '-o', 'commit=c2/testcase=aim7'])

      expect(options[:compare_different_rts]).to be true
    end

    it 'starts from no axes when -o comes first' do
      options = described_class.parse_argv(['-o', 'commit=c2'])

      expect(options[:mresult_roots]).to eq [{ 'commit' => 'c2' }]
    end

    it 'sets the flags of -m, -a and -k' do
      options = described_class.parse_argv(%w[-m -a -k c1])

      expect(options).to include(more_stats: true, use_all_stat_keys: true, filter_kpi_stat_keys: true)
    end

    it 'takes the perf profile threshold of -p as a float' do
      options = described_class.parse_argv(%w[-p 0.5 c1])

      expect(options[:perf_profile_threshold]).to eq 0.5
    end

    context 'with job directories' do
      let(:tmp) { Dir.mktmpdir }

      let(:node) do
        Struct.new(:mresult_root_path, :present) do
          def exist?
            present
          end
        end
      end

      let(:job) { Struct.new(:axes) }

      before do
        %w[one two missing].each { |name| FileUtils.mkdir_p("#{tmp}/#{name}") }
        allow(described_class).to receive(:each_job_in_dir) { |dir, name| [job.new({ dir: dir, name: name })] }
        table_set = instance_double(MResultRootTableSet)
        allow(MResultRootTableSet).to receive(:instance).and_return(table_set)
        allow(table_set).to receive(:open_node) { |axes| node.new("/rt#{axes[:dir]}", !axes[:dir].end_with?('missing')) }
      end

      after { FileUtils.remove_entry(tmp) }

      it 'collects the result roots of a job directory' do
        options = described_class.parse_argv(['-j', "#{tmp}/one"])

        expect(options[:mresult_roots].map(&:mresult_root_path)).to eq ["/rt#{tmp}/one"]
        expect(options).not_to include(:compare_different_rts)
      end

      it 'looks for the yaml files of one job directory' do
        described_class.parse_argv(['-j', "#{tmp}/one"])

        expect(described_class).to have_received(:each_job_in_dir).with("#{tmp}/one", '*.yaml')
      end

      it 'drops the missing result roots' do
        options = described_class.parse_argv(['-j', "#{tmp}/one", '-j', "#{tmp}/missing"])

        expect(options[:mresult_roots].map(&:mresult_root_path)).to eq ["/rt#{tmp}/one"]
      end

      it 'compares different result roots of several job directories by their job.yaml' do
        options = described_class.parse_argv(['-j', "#{tmp}/one", '-j', "#{tmp}/two"])

        expect(options[:compare_different_rts]).to be true
        expect(described_class).to have_received(:each_job_in_dir).with("#{tmp}/two", 'job.yaml')
        expect(options[:mresult_roots].size).to eq 2
      end

      context 'when the job directories are the runs of one result root' do
        before do
          shared = node.new(tmp, true)
          allow(MResultRootTableSet.instance).to receive(:open_node).and_return(shared)
        end

        it 'compares those runs' do
          options = described_class.parse_argv(['-j', "#{tmp}/one/", '-j', "#{tmp}/two"])

          expect(options[:compare_runs]).to eq %w[one two]
        end

        it 'leaves out a directory that is not a run of the result root' do
          FileUtils.mkdir_p("#{tmp}/other/two")
          options = described_class.parse_argv(['-j', "#{tmp}/one", '-j', "#{tmp}/other/two"])

          expect(options[:compare_runs]).to eq %w[one]
        end
      end
    end
  end
end
