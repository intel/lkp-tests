require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

# tools/verify/changed-languages tells the GitHub workflow which linters a change needs. These examples pin that it
# reads the whole series of commits (not the head commit), picks a file by what lint-files and the Rakefile lint, and
# falls back to checking everything when it cannot tell.
describe 'tools/verify/changed-languages' do
  let(:root) { File.expand_path('../../..', __dir__) }
  let(:script) { File.join(root, 'tools/verify/changed-languages') }
  let(:git_env) { { 'GIT_DIR' => nil, 'GIT_WORK_TREE' => nil, 'GIT_INDEX_FILE' => nil } }
  let(:all_languages) { %w[ruby python shell yaml groovy ansible frontend] }

  def git(dir, *args)
    out, err, status = Open3.capture3(git_env, 'git', '-c', 'user.name=spec', '-c', 'user.email=spec@example.com', *args, chdir: dir)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    out.strip
  end

  def commit(dir, files, message: 'change')
    files.each do |name, content|
      path = File.join(dir, name)
      FileUtils.mkdir_p(File.dirname(path))
      content.nil? ? FileUtils.rm_f(path) : File.write(path, content)
    end

    git(dir, 'add', '-A')
    git(dir, 'commit', '-q', '-m', message)
    git(dir, 'rev-parse', 'HEAD')
  end

  def run_script(dir, *args)
    out, err, status = Open3.capture3(git_env, 'ruby', script, *args, chdir: dir)
    raise "changed-languages failed: #{err}" unless status.success?

    out.lines.to_h { |line| line.chomp.split('=') }.transform_values { |value| value == 'true' }
  end

  def with_repo
    Dir.mktmpdir('changed-languages-spec-') do |dir|
      dir = File.realpath(dir)
      git(dir, 'init', '-q')
      yield dir, commit(dir, { 'README.md' => "base\n" })
    end
  end

  # the languages whose linter the change needs; `sort`, `full`, `repo` and `code` are answers of another kind
  def changed_set(dir, base)
    run_script(dir, base).select { |language, hit| hit && all_languages.include?(language) }.keys
  end

  it 'finds nothing to lint in a change of documentation only' do
    with_repo do |dir, base|
      commit(dir, { 'doc/guide.md' => "text\n", 'README.md' => "new\n" })

      expect(changed_set(dir, base)).to be_empty
    end
  end

  it 'asks only the language of the changed file' do
    with_repo do |dir, base|
      commit(dir, { 'lib/a.rb' => "puts 1\n" })

      expect(changed_set(dir, base)).to eq(%w[ruby])
    end
  end

  it 'picks an extension-less file by its shebang, like lint-files and the groovylint task' do
    with_repo do |dir, base|
      commit(dir, { 'bin/tool' => "#!/usr/bin/env python3\n" })
      expect(changed_set(dir, base)).to eq(%w[python])

      second = git(dir, 'rev-parse', 'HEAD')
      commit(dir, { 'bin/pipeline' => "#!/usr/bin/env groovy\n", 'bin/run' => "#!/bin/bash\n" })
      expect(changed_set(dir, second)).to contain_exactly('groovy', 'shell')
    end
  end

  it 'counts every commit of a series, not only the last one' do
    with_repo do |dir, base|
      commit(dir, { 'lib/a.rb' => "puts 1\n" })
      commit(dir, { 'doc/guide.md' => "text\n" })

      expect(changed_set(dir, base)).to eq(%w[ruby])
    end
  end

  it 'asks the language of a config file, and yaml for a yaml file' do
    with_repo do |dir, base|
      commit(dir, { '.pylintrc' => "[MAIN]\n", 'jobs/a.yaml' => "a: 1\n", 'web/frontend/src/a.txt' => "x\n", 'devops/ansible/site.txt' => "x\n" })

      expect(changed_set(dir, base)).to contain_exactly('python', 'yaml', 'frontend', 'ansible')
    end
  end

  it 'asks every language when the workflow, the Rakefile or the lint exclusions change' do
    with_repo do |dir, base|
      %w[.github/workflows/code.yml Rakefile etc/lint-exclude.yml].each do |name|
        commit(dir, { name => "x\n" })

        expect(changed_set(dir, base)).to match_array(all_languages), name
      end
    end
  end

  it 'does not ask a language for a deleted file it can no longer read' do
    with_repo do |dir, _base|
      added = commit(dir, { 'lib/a.sh' => "#!/bin/bash\n", 'doc/a.md' => "x\n" })
      commit(dir, { 'lib/a.sh' => nil })

      expect(changed_set(dir, added)).to be_empty
    end
  end

  it 'asks every language when there is no base, or git cannot diff against it' do
    with_repo do |dir, _base|
      expect(run_script(dir, '').keys).to include(*all_languages, 'sort', 'full')
      expect(run_script(dir, '').values).to all(be true)
      expect(changed_set(dir, '')).to match_array(all_languages)
      expect(changed_set(dir, '0' * 40)).to match_array(all_languages)
    end
  end

  it 'asks the sort check only for a change that has a file tools/sort-files sorts' do
    with_repo do |dir, base|
      commit(dir, { 'doc/developer/reviewed-code.txt' => "a\n", 'llm/app/agent.py' => "x = 1\n", 'README.md' => "new\n" })

      expect(run_script(dir, base)).to include('sort' => false, 'python' => true)

      second = git(dir, 'rev-parse', 'HEAD')
      commit(dir, { 'etc/list' => "b\na\n" })
      expect(run_script(dir, second)).to include('sort' => true)

      third = git(dir, 'rev-parse', 'HEAD')
      commit(dir, { 'lib/a.rb' => "puts 1\n" })
      expect(run_script(dir, third)).to include('sort' => true)
    end
  end

  it 'asks the sort check for a change of the workflow, the Rakefile or the lint exclusions' do
    with_repo do |dir, base|
      %w[.github/workflows/code.yml Rakefile etc/lint-exclude.yml].each do |name|
        commit(dir, { name => "x\n" })

        expect(run_script(dir, base)).to include('sort' => true), name
      end
    end
  end

  it 'asks for a full lint only when the change is to the lint logic itself' do
    with_repo do |dir, base|
      commit(dir, { 'lib/a.rb' => "puts 1\n", 'llm/a.py' => "x = 1\n", 'jobs/a.yaml' => "a: 1\n", 'tools/a.groovy' => "x\n" })
      expect(run_script(dir, base)).to include('full' => false)

      %w[Rakefile .github/workflows/code.yml etc/lint-exclude.yml tools/verify/lint-files .pylintrc .rubocop.yml
         requirements.txt .shellcheckrc].each do |name|
        # the lint exclusions are read as YAML by the later runs of lint-files
        head = commit(dir, { name => "{}\n" })

        expect(run_script(dir, git(dir, 'rev-parse', "#{head}~1"))).to include('full' => true), name
      end
    end
  end
end
