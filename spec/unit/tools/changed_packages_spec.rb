require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

# tools/verify/changed-packages tells the GitHub workflow whether the package tests (an image build plus
# tools/test-packages in it) are needed. These examples pin the files that reach the mapping, the installers and the
# image, the files that must not (Ruby libraries, docs), and the fallback to testing when the base is unknown.
describe 'tools/verify/changed-packages' do
  let(:root) { File.expand_path('../../..', __dir__) }
  let(:script) { File.join(root, 'tools/verify/changed-packages') }
  let(:git_env) { { 'GIT_DIR' => nil, 'GIT_WORK_TREE' => nil, 'GIT_INDEX_FILE' => nil } }

  def git(dir, *args)
    out, err, status = Open3.capture3(git_env, 'git', '-c', 'user.name=spec', '-c', 'user.email=spec@example.com', *args, chdir: dir)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    out.strip
  end

  def commit(dir, files)
    files.each do |name, content|
      path = File.join(dir, name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
    end

    git(dir, 'add', '-A')
    git(dir, 'commit', '-q', '-m', 'change')
    git(dir, 'rev-parse', 'HEAD')
  end

  def packages?(dir, *args)
    out, err, status = Open3.capture3(git_env, 'bash', script, *args, chdir: dir)
    raise "changed-packages failed: #{err}" unless status.success?

    out.chomp == 'packages=true'
  end

  def with_repo
    Dir.mktmpdir('changed-packages-spec-') do |dir|
      dir = File.realpath(dir)
      git(dir, 'init', '-q')
      yield dir, commit(dir, { 'README.md' => "base\n" })
    end
  end

  [
    'programs/stress-ng/pkg/depends',
    'programs/stress-ng/pkg/depends-v2',
    'distro/depends/lkp-dev',
    'distro/adaptation/opensuse/16.1',
    'distro/adaptation/debian/default',
    'distro/installer/opensuse',
    'lib/install.sh',
    'lib/detect-system.sh',
    'docker/opensuse/Dockerfile',
    'tools/test-packages',
    'bin/lkp',
    'lkp-exec/install',
    '.github/workflows/code.yml'
  ].each do |file|
    it "needs the package tests when #{file} changes" do
      with_repo do |dir, base|
        commit(dir, { file => "x\n" })

        expect(packages?(dir, base)).to be true
      end
    end
  end

  [
    'lib/lkp_job.rb',
    'lib/bisect/bisect.rb',
    'lib/log.sh.rb',
    'tools/ktest/stat-tbox-util',
    'stats/dmesg',
    'jobs/boot.yaml',
    'spec/unit/lib/foo_spec.rb',
    'distro/adaptation/README.md',
    'doc/guide.md'
  ].each do |file|
    it "skips the package tests when only #{file} changes" do
      with_repo do |dir, base|
        commit(dir, { file => "x\n" })

        expect(packages?(dir, base)).to be false
      end
    end
  end

  it 'reads the whole series of commits, not the head commit' do
    with_repo do |dir, base|
      commit(dir, { 'distro/adaptation/opensuse/default' => "a: b\n" })
      commit(dir, { 'doc/guide.md' => "text\n" })

      expect(packages?(dir, base)).to be true
    end
  end

  it 'tests the packages when the base is empty or unknown' do
    with_repo do |dir, _base|
      expect(packages?(dir, '')).to be true
      expect(packages?(dir, '0' * 40)).to be true
    end
  end
end
