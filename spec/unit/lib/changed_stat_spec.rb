require 'spec_helper'
require 'json'
require 'tmpdir'
require 'yaml'
require "#{LKP_SRC}/lib/changed_stat"
require "#{LKP_SRC}/lib/stats"

describe 'LKP::ChangedStat' do
  after do
    LKP::ChangedStat.singleton_class.cache_store(:project_git).clear
  end

  describe '.project_git' do
    it 'caches the Git::Base object per (project, remote), calling Git.open only once' do
      git = instance_double(Git::Base)
      allow(Git).to receive(:open).with(project: 'linux', remote: 'linus').and_return(git)

      first = LKP::ChangedStat.project_git('linux', 'linus')
      second = LKP::ChangedStat.project_git('linux', 'linus')

      expect(first).to be(git)
      expect(second).to be(git)
      expect(Git).to have_received(:open).once
    end

    it 'opens a distinct object for a different (project, remote) key' do
      git_a = instance_double(Git::Base)
      git_b = instance_double(Git::Base)
      allow(Git).to receive(:open).with(project: 'linux', remote: 'linus').and_return(git_a)
      allow(Git).to receive(:open).with(project: 'dpdk', remote: nil).and_return(git_b)

      expect(LKP::ChangedStat.project_git('linux', 'linus')).to be(git_a)
      expect(LKP::ChangedStat.project_git('dpdk', nil)).to be(git_b)
    end
  end

  describe '.refresh_project_git' do
    it 'discards the cached object and returns a freshly opened one for the same key' do
      stale_git = instance_double(Git::Base)
      fresh_git = instance_double(Git::Base)
      allow(Git).to receive(:open).with(project: 'linux', remote: 'linus').and_return(stale_git, fresh_git)

      cached = LKP::ChangedStat.project_git('linux', 'linus')
      expect(cached).to be(stale_git)

      refreshed = LKP::ChangedStat.refresh_project_git('linux', 'linus')
      expect(refreshed).to be(fresh_git)

      # the refreshed object is now the one served from cache
      expect(LKP::ChangedStat.project_git('linux', 'linus')).to be(fresh_git)
    end
  end

  describe '#change?' do
    let(:sorted_a) { [1, 2, 3] }
    let(:sorted_b) { [4, 5, 6] }
    let(:options) { {} }
    let(:changed_stat) { LKP::ChangedStat.new('stat', sorted_a, sorted_b, options) }
    let(:logs) { [] }

    before { allow(changed_stat).to receive(:log_debug) { |message| logs << message } }

    context 'without a distance option' do
      {
        'b is above a' => [[1, 2, 3], [4, 5, 6], true],
        'a is above b' => [[4, 5, 6], [1, 2, 3], true],
        'a and b overlap' => [[1, 2, 3], [2, 3, 4], false],
        'b is above the mean of a only' => [[1, 2, 10], [3, 4, 5], false]
      }.each do |name, (a, b, expected)|
        it "returns #{expected} when #{name}" do
          changed = LKP::ChangedStat.new('stat', a, b, {})

          expect(changed.change?).to be expected
        end
      end

      context 'when the cause of the stat is traced' do
        let(:options) { { 'trace_cause' => 'stat' } }
        let(:sorted_a) { [1, 2, 3] }
        let(:sorted_b) { [2, 3, 4] }

        it 'logs why neither direction counts as a change' do
          expect(changed_stat.change?).to be false
          expect(logs).to eq [
            'not cs | cause: NOT: min_b (2) > mean_a (2) && mean_b (3) > max_a (3)',
            'not cs | cause: NOT: min_a (1) > mean_b (3) && mean_a (2) > max_b (4)',
            'cs | cs: #<OpenStruct sorted_a=[1, 2, 3], min_a=1, mean_a=2, max_a=3, ' \
            'sorted_b=[2, 3, 4], min_b=2, mean_b=3, max_b=4, stat="stat">'
          ]
        end
      end

      context 'when another stat is traced' do
        let(:options) { { 'trace_cause' => 'other' } }
        let(:sorted_a) { [1, 2, 3] }
        let(:sorted_b) { [2, 3, 4] }

        it 'logs nothing' do
          changed_stat.change?

          expect(logs).to be_empty
        end
      end
    end

    context 'with a distance option' do
      let(:options) { { 'distance' => 2 } }

      {
        'integers are next to each other' => [[1, 2], [3, 4], false],
        'integers of larger samples are next to each other' => [[1, 2, 3], [4, 5, 6], false],
        'a small sample b is far above a' => [[1, 2], [10, 11], true],
        'a small sample a is far above b' => [[10, 11], [1, 2], true],
        'a small sample b is not far enough above a' => [[1, 2], [4, 5], false],
        'a small sample of floats is not far enough' => [[1.0, 2.0], [3.0, 4.0], false],
        'larger samples b is far above a' => [[1, 2, 3], [10, 11, 12], true],
        'larger samples a is far above b' => [[10, 11, 12], [1, 2, 3], true],
        'larger samples b is not far enough above a' => [[1, 2, 3], [5, 6, 7], false],
        'larger samples a is not far enough above b' => [[5, 6, 7], [1, 2, 3], false]
      }.each do |name, (a, b, expected)|
        it "returns #{expected} when #{name}" do
          changed = LKP::ChangedStat.new('stat', a, b, options.dup)

          expect(changed.change?).to be expected
        end
      end

      context 'when the cause of the stat is traced' do
        let(:options) { { 'distance' => 2, 'trace_cause' => 'stat' } }

        context 'with small samples that are far apart in neither direction' do
          let(:sorted_a) { [1, 2] }
          let(:sorted_b) { [4, 5] }

          it 'logs the gap of both directions' do
            changed_stat.change?

            expect(logs.first(2)).to eq [
              'not cs | cause: NOT: min_b (4) - max_a (2) > min_gap (2)',
              'not cs | cause: NOT: min_a (1) - max_b (5) > min_gap (2)'
            ]
          end
        end

        context 'with next to each other integers' do
          let(:sorted_a) { [1, 2] }
          let(:sorted_b) { [3, 4] }

          it 'logs the adjacency and the stat' do
            changed_stat.change?

            expect(logs.first).to eq 'not cs | cause: min_a (1) - max_b (4) == 1 || min_b (3) - max_a (2) == 1'
            expect(logs.size).to eq 2
          end
        end

        context 'with larger samples that are not far enough' do
          let(:sorted_a) { [1, 2, 3] }
          let(:sorted_b) { [5, 6, 7] }

          it 'logs the gap of both directions' do
            changed_stat.change?

            expect(logs.first(2)).to eq [
              'not cs | cause: NOT: min_b (5) > max_a (3) && (min_b (5) - max_a (3)) > (mean_b (6) - mean_a (2)) / 2',
              'not cs | cause: NOT: min_a (1) > max_b (7) && (min_a (1) - max_b (7)) > (mean_a (2) - mean_b (6)) / 2'
            ]
          end
        end
      end
    end
  end

  describe '.load_base_matrix' do
    def klass
      LKP::ChangedStat
    end

    def tmp
      @tmp ||= Dir.mktmpdir
    end

    def matrix_path
      "#{tmp}/head".tap { |path| FileUtils.mkdir_p(path) }
    end

    def head_matrix
      @head_matrix ||= {}
    end

    def options
      @options ||= { 'branch' => 'linus/master' }
    end

    def version
      'v6.2-rc1'
    end

    def exact_match
      false
    end

    def tag_names
      ['v6.2-rc1']
    end

    def order
      20
    end

    def tags_with_order
      @tags_with_order ||= [['v6.2', 21], ['v6.2-rc1', 20], ['v6.1', 19], ['v6.1-rc8', 18], ['v6.0', 17]]
    end

    def tags2shas
      {}
    end

    def gcommit
      @gcommit ||= instance_double(Git::Object::Commit, last_release_tag: [version, exact_match])
    end

    def git
      @git ||= instance_double(Git::Base, project: 'linux', tag_names:, commit_exist?: true, gcommit:, release_tag_order: order,
                                          release_tags_with_order: tags_with_order, release_shas_by_tag: tags2shas,
                                          first_sha: 'first')
    end

    def fake_result_path
      base = "#{tmp}/base"
      Class.new(Hash) do
        define_method(:parse_result_root) do |_path|
          merge!('commit' => 'headsha', 'kconfig' => 'defconfig', 'compiler' => 'gcc', 'testcase' => 'vm-scalability')
        end

        define_method(:_result_root) { "#{base}/#{self['commit']}" }
      end
    end

    def write_matrix(name, matrix = { 'stat.x' => [1.0], 'stats_source' => ['source'] })
      FileUtils.mkdir_p("#{tmp}/base/#{name}")
      File.write("#{tmp}/base/#{name}/matrix.json", JSON.generate(matrix))
    end

    def load_base_matrix
      klass.load_base_matrix(matrix_path, head_matrix, options)
    end

    before do
      allow(ResultPath).to receive(:new).and_return(fake_result_path.new)
      allow(klass).to receive_messages(project_git: git, vmlinuz_dir: "#{tmp}/vmlinuz", functional_test?: false)
      allow(klass).to receive(:log_debug)
      allow(klass).to receive(:log_warn)
      allow(klass).to receive(:log_error)
    end

    after { FileUtils.remove_entry(tmp) }

    it 'opens the git of the project on the remote of the branch' do
      load_base_matrix

      expect(klass).to have_received(:project_git).with('linux', 'linus')
    end

    context 'with a project of another axis' do
      def options
        @options ||= { 'bisect_project' => 'dpdk', 'bisect_axis' => 'dpdk_commit', 'dpdk_branch' => 'origin/main' }
      end

      def fake_result_path
        Class.new(Hash) do
          define_method(:parse_result_root) { |_path| merge!('dpdk_commit' => 'dpdksha') }
          define_method(:_result_root) { "#{__dir__}/none" }
        end
      end

      it 'takes the remote from the branch of the axis' do
        load_base_matrix

        expect(klass).to have_received(:project_git).with('dpdk', 'origin')
      end
    end

    context 'without a branch' do
      def options
        @options ||= {}
      end

      it 'opens the git without a remote' do
        load_base_matrix

        expect(klass).to have_received(:project_git).with('linux', nil)
      end
    end

    it 'returns nil when the git cannot be opened' do
      allow(klass).to receive(:project_git).and_raise(StandardError, 'no repo')

      expect(load_base_matrix).to be_nil
      expect(klass).to have_received(:log_error).with(an_instance_of(StandardError))
    end

    context 'when the project has no tag' do
      def tag_names
        []
      end

      it 'returns nil when the matrix of the first commit is missing' do
        expect(load_base_matrix).to be_nil
        expect(klass).to have_received(:log_warn).with(%r{base/first/matrix.json doesn't exist})
      end

      it 'returns the matrix of the first commit' do
        write_matrix('first', 'stat.x' => [5])

        expect(load_base_matrix).to eq('stat.x' => [5])
      end
    end

    it 'returns nil when the commit is not in the git' do
      allow(git).to receive(:commit_exist?).and_return(false)

      expect(load_base_matrix).to be_nil
    end

    it 'returns nil when the release tag of the commit cannot be found' do
      allow(gcommit).to receive(:last_release_tag).and_raise(StandardError, 'bad commit')

      expect(load_base_matrix).to be_nil
      expect(klass).to have_received(:log_error).with(an_instance_of(StandardError))
    end

    context 'when a linux commit has no release tag' do
      def version
        nil
      end

      def context_dir
        "#{tmp}/vmlinuz".tap { |dir| FileUtils.mkdir_p(dir) }
      end

      it 'returns nil without the rc tag in the context of the kernel' do
        expect(load_base_matrix).to be_nil
        expect(klass).to have_received(:log_error).with('Cannot get base RC commit for headsha')
      end

      it 'takes the rc tag from the context of the kernel' do
        File.write("#{context_dir}/context.yaml", YAML.dump('rc_tag' => 'v6.2-rc1'))
        write_matrix('v6.2-rc1')
        write_matrix('v6.1')
        write_matrix('v6.1-rc8')

        expect(load_base_matrix.keys).to include('stat.x')
        expect(git).to have_received(:release_tag_order).with('v6.2-rc1')
      end

      it 'returns nil when the context has no rc tag' do
        File.write("#{context_dir}/context.yaml", YAML.dump('other' => 1))

        expect(load_base_matrix).to be_nil
      end
    end

    context 'when the order of the version is unknown' do
      def fresh_git
        @fresh_git ||= instance_double(Git::Base, release_tags_with_order: [], release_shas_by_tag: {})
      end

      def fresh_commit
        @fresh_commit ||= instance_double(Git::Object::Commit, last_release_tag: ['v6.2-rc1', false])
      end

      before do
        allow(git).to receive(:release_tag_order).and_return(nil)
        allow(klass).to receive(:refresh_project_git).with('linux', 'linus').and_return(fresh_git)
        allow(fresh_git).to receive_messages(gcommit: fresh_commit, release_tag_order: nil)
      end

      it 'reopens the git and gives up when the order is still unknown' do
        expect(load_base_matrix).to be_nil
        expect(klass).to have_received(:log_error).with('unknown version matrix', anything)
      end

      it 'reopens the git and goes on when the order is known then' do
        allow(fresh_git).to receive(:release_tag_order).and_return(20)

        expect(load_base_matrix).to be_nil
        expect(klass).not_to have_received(:log_error)
        expect(fresh_git).to have_received(:release_tags_with_order)
      end
    end

    context 'when release matrices exist' do
      before do
        %w[v6.2-rc1 v6.1 v6.1-rc8 v6.0].each { |tag| write_matrix(tag, 'stat.x' => [1.0, 1.0], 'stats_source' => %w[a b]) }
      end

      it 'merges the matrices of the tags that are not newer than the commit' do
        matrix = load_base_matrix

        expect(matrix['stat.x']).to eq [1.0] * 6
        expect(matrix['stats_source']).to eq %w[a b a b a b]
      end

      it 'records the first tag as the good commit and every merged matrix' do
        load_base_matrix

        expect(options['good_commit']).to eq 'v6.2-rc1'
        expect(options['base_matrixes'].keys).to eq %w[v6.2-rc1 v6.1 v6.1-rc8]
      end

      it 'stops after the first release candidate when it has columns enough' do
        write_matrix('v6.2-rc1', 'stat.x' => [1.0] * 4, 'stats_source' => %w[a b c d])

        load_base_matrix

        expect(options['base_matrixes'].keys).to eq %w[v6.2-rc1]
      end

      it 'stops at the tag older than the first kernel kbuild builds' do
        tags_with_order.insert(3, ['v4.16-rc7', 100])

        load_base_matrix

        expect(options['base_matrixes'].keys).to eq %w[v6.2-rc1 v6.1]
      end

      context 'with an exact match' do
        def version
          'v6.2'
        end

        def exact_match
          true
        end

        def order
          21
        end

        before { write_matrix('v6.2') }

        it 'skips the version itself and its release candidates' do
          load_base_matrix

          expect(options['base_matrixes'].keys).to eq %w[v6.1 v6.1-rc8 v6.0]
        end
      end

      context 'with a stable tag after enough columns' do
        def tags_with_order
          @tags_with_order ||= [['v6.2-rc1', 20], ['v6.1.2', 19], ['v6.1.1', 18], ['v6.1', 17]]
        end

        before do
          %w[v6.1.2 v6.1.1].each { |tag| write_matrix(tag, 'stat.x' => [1.0], 'stats_source' => %w[a b c]) }
        end

        it 'stops before it' do
          load_base_matrix

          expect(options['base_matrixes'].keys).to eq %w[v6.2-rc1 v6.1.2 v6.1.1]
        end
      end

      context 'with a matrix that only exists under the sha of a tag' do
        def tags2shas
          { 'v6.1' => 'sha61' }
        end

        before do
          FileUtils.rm_rf("#{tmp}/base/v6.1")
          write_matrix('sha61')
        end

        it 'reads the matrix of the sha' do
          load_base_matrix

          expect(options['base_matrixes'].keys).to eq %w[v6.2-rc1 v6.1 v6.1-rc8 v6.0]
        end
      end

      context 'with a tag that has neither a matrix nor a sha' do
        before { FileUtils.rm_rf("#{tmp}/base/v6.1") }

        it 'skips the tag' do
          load_base_matrix

          expect(options['base_matrixes'].keys).to eq %w[v6.2-rc1 v6.1-rc8 v6.0]
        end
      end

      context 'with an unreadable matrix' do
        before { File.write("#{tmp}/base/v6.1/matrix.json", '{') }

        it 'skips the tag' do
          load_base_matrix

          expect(options['base_matrixes'].keys).to eq %w[v6.2-rc1 v6.1-rc8 v6.0]
          expect(klass).to have_received(:log_error).at_least(:once)
        end
      end
    end

    context 'when there are too few columns' do
      before do
        write_matrix('v6.2-rc1')
        write_matrix('v6.1')
      end

      it 'returns nil' do
        expect(load_base_matrix).to be_nil
        expect(options).not_to include('good_commit')
      end

      it 'returns the matrix for a functional test' do
        allow(klass).to receive(:functional_test?).with('vm-scalability').and_return(true)

        expect(load_base_matrix).to include('stat.x')
      end

      it 'returns the matrix when the head run is incomplete' do
        head_matrix['last_state.is_incomplete_run'] = [1]

        expect(load_base_matrix).to include('stat.x')
      end

      it 'returns the matrix when the head run has boot failures' do
        head_matrix['dmesg.boot_failures'] = [1]

        expect(load_base_matrix).to include('stat.x')
      end

      it 'returns the matrix when the head run has stderr' do
        head_matrix['stderr.has_stderr'] = [1]

        expect(load_base_matrix).to include('stat.x')
      end
    end

    it 'returns nil when no release matrix exists' do
      expect(load_base_matrix).to be_nil
      expect(klass).to have_received(:log_debug).with(/no release matrix was found/)
    end
  end
end
