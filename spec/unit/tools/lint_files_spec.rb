require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'
require 'yaml'

# tools/verify/lint-files decides which files the linters check, for the lint
# rake tasks of every repo and the pre-commit hook. These examples pin how it
# classifies a file and that the rake tasks really ask it.
describe 'tools/verify/lint-files' do
  let(:root) { File.expand_path('../../..', __dir__) }
  let(:script) { File.join(root, 'tools/verify/lint-files') }

  def lint_files(*args)
    out, err, status = Open3.capture3(script, *args, chdir: @scratch_dir || root)
    raise "lint-files #{args.join(' ')} failed: #{err}" unless status.success?

    out.split("\n")
  end

  def write_file(dir, name, content, mode: 0o644)
    path = File.join(dir, name)
    File.write(path, content)
    File.chmod(mode, path)
    path
  end

  # The script only accepts paths inside its repo, which is its working directory
  # when there is no git, so the scratch files are the repo of a throw-away directory
  # and the checkout need not be writable.
  def with_scratch_dir
    Dir.mktmpdir('lint-files-spec-') do |dir|
      @scratch_dir = File.realpath(dir)
      yield @scratch_dir
    ensure
      @scratch_dir = nil
    end
  end

  describe 'classification' do
    it 'picks files by extension' do
      with_scratch_dir do |dir|
        files = %w[a.rb a.rake a.py a.sh a.bash a.txt a.sh.j2].map { |name| write_file(dir, name, "plain\n") }

        expect(lint_files('ruby', *files).map { |f| File.basename(f) }).to contain_exactly('a.rb', 'a.rake')
        expect(lint_files('python', *files).map { |f| File.basename(f) }).to contain_exactly('a.py')
        expect(lint_files('shell', *files).map { |f| File.basename(f) }).to contain_exactly('a.sh', 'a.bash')
      end
    end

    it 'picks extension-less files by shebang' do
      with_scratch_dir do |dir|
        scripts = {
          'r' => "#!/usr/bin/env ruby\n", 'p' => "#!/usr/bin/python3\n", 'b' => "#!/bin/bash -e\n",
          's' => "#! /bin/sh\n", 'e' => "#!/usr/bin/env bash\n", 'n' => "no shebang\n"
        }
        files = scripts.map { |name, content| write_file(dir, name, content) }
        pick = ->(language) { lint_files(language, *files).map { |f| File.basename(f) } }

        expect(pick.call('ruby')).to eq(%w[r])
        expect(pick.call('python')).to eq(%w[p])
        expect(pick.call('shell')).to contain_exactly('b', 's', 'e')
      end
    end

    it 'leaves out a big extension-less file, a symlink and a missing file' do
      with_scratch_dir do |dir|
        big = write_file(dir, 'big', "#!/bin/bash\n#{'#' * (101 * 1024)}\n")
        real = write_file(dir, 'real.sh', "#!/bin/bash\n")
        link = File.join(dir, 'link.sh')
        File.symlink(real, link)

        expect(lint_files('shell', big, link, File.join(dir, 'missing.sh'), real)).to eq([real])
      end
    end

    it 'picks a non-executable library, which the rake tasks once skipped' do
      with_scratch_dir do |dir|
        lib = write_file(dir, 'lib.sh', "#!/bin/sh\n", mode: 0o644)
        dotfile = write_file(dir, 'shared_alias', "#!/bin/sh\n", mode: 0o644)

        expect(lint_files('shell', lib, dotfile)).to contain_exactly(lib, dotfile)
      end
    end

    it 'does not claim one file for two languages' do
      lists = %w[ruby python shell].to_h { |language| [language, lint_files(language)] }

      expect(lists.values.flatten.tally.select { |_, count| count > 1 }.keys).to be_empty
      expect(lists.fetch('ruby')).not_to be_empty
      expect(lists.fetch('shell')).not_to be_empty
    end
  end

  describe 'exclusions' do
    it 'skips the paths in etc/lint-exclude.yml' do
      listed = YAML.load_file(File.join(root, 'etc/lint-exclude.yml')).keys
      all = %w[ruby python shell].flat_map { |language| lint_files(language) }

      expect(all.select { |path| listed.any? { |entry| entry.end_with?('/') ? path.start_with?(entry) : path == entry } }).to be_empty
    end

    it 'drops what --except names' do
      with_scratch_dir do |dir|
        kept = write_file(dir, 'kept.sh', "echo kept\n")
        skipped = write_file(dir, 'skipped.sh', "echo skipped\n")
        yaml = write_file(dir, 'skip.yml', "#{File.basename(skipped)}: 'test'\n")

        expect(lint_files('shell', kept, skipped)).to contain_exactly(kept, skipped)
        expect(lint_files('--except', File.basename(yaml), 'shell', kept, skipped)).to eq([kept])
      end
    end

    it 'skips scratch and worktree directories' do
      with_scratch_dir do |dir|
        %w[workspace_tmp .claude/worktrees node_modules].each do |skipped|
          FileUtils.mkdir_p(File.join(dir, skipped))
          write_file(dir, File.join(skipped, 'a.rb'), "x = 1\n")
        end

        write_file(dir, 'a.rb', "x = 1\n")

        expect(lint_files('ruby')).to eq(['a.rb'])
      end
    end

    it 'lists only paths that exist, so an entry cannot go stale unnoticed' do
      missing = YAML.load_file(File.join(root, 'etc/lint-exclude.yml')).keys.reject { |path| File.exist?(File.join(root, path)) }

      expect(missing).to be_empty, "etc/lint-exclude.yml lists paths that no longer exist: #{missing.join(', ')}"
    end
  end

  describe 'users' do
    let(:rakefile) { File.read(File.join(root, 'Rakefile')) }

    it 'is what every lint rake task takes its files from' do
      # a Rakefile that wraps lint_files in a helper (task_files) still takes its files from it
      expect(rakefile).to include("lint_files('ruby')")
      expect(rakefile).to match(/(lint_files|task_files)\('python'/)
      expect(rakefile.scan(/(lint_files|lint_files_cmd|task_files)\('shell'/).size).to be >= 3
      expect(rakefile).not_to include('^#!/.*bash$')
    end
  end
end
