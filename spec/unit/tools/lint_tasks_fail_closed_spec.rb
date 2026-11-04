require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

# The real Rakefile runs in a throwaway directory beside a stub tools/verify/lint-files,
# to pin that a lint task whose file list cannot be had stops instead of reporting OK
# after checking nothing: an empty list would reach xargs, shfmt (which then reads
# stdin) or a linter that falls back to the whole tree.
describe 'lint rake tasks' do
  let(:root) { File.expand_path('../../..', __dir__) }
  let(:env) { { 'BUNDLE_GEMFILE' => File.join(root, 'Gemfile') } }

  let(:listing_stub) do
    <<~RUBY
      #!/usr/bin/env ruby
      print({ 'ruby' => "clean.rb\\0", 'python' => "clean.py\\0", 'shell' => "clean.sh\\0" }.fetch(ARGV.last))
    RUBY
  end

  def run_task(task, lint_files_body)
    out = nil
    status = nil

    Dir.mktmpdir('lint-tasks-spec') do |dir|
      FileUtils.cp(File.join(root, 'Rakefile'), dir)
      FileUtils.mkdir_p(File.join(dir, 'tools/verify'))
      File.write(File.join(dir, 'tools/verify/lint-files'), lint_files_body)
      File.write(File.join(dir, 'clean.rb'), "puts 1\n")
      File.write(File.join(dir, 'clean.py'), "print(1)\n")
      File.write(File.join(dir, 'clean.sh'), "#!/bin/bash\necho ok\n")
      out, status = Open3.capture2e(env, 'bundle', 'exec', 'rake', task, chdir: dir)
    end

    [out, status]
  end

  { 'syntax' => /syntax OK/, 'shellcheck' => /shellcheck \(.*\) OK/ }.each do |task, ok_line|
    describe "rake #{task}" do
      before { skip "#{task} is not installed" if task == 'shellcheck' && !system('which shellcheck >/dev/null 2>&1') }

      it 'checks the files lint-files lists' do
        out, status = run_task(task, listing_stub)

        expect(status).to be_success, out
        expect(out).to match(ok_line)
      end

      it 'stops when lint-files fails' do
        out, status = run_task(task, "#!/usr/bin/env ruby\nwarn 'boom'\nexit 2\n")

        expect(status).not_to be_success
        expect(out).not_to match(ok_line)
      end

      it 'stops when lint-files lists no file' do
        out, status = run_task(task, "#!/usr/bin/env ruby\n")

        expect(status).not_to be_success
        expect(out).not_to match(ok_line)
      end
    end
  end
end
