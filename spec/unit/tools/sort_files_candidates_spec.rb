require 'spec_helper'
require 'open3'

# `tools/sort-files --candidates` answers from the names of a change alone whether there is anything to sort, so the
# workflow can skip the sort check for a change of documents or Python files (tools/verify/changed-languages). It may
# say yes for a file the sweep then skips, never no for a file it sorts: these examples hold it to the real sweep.
describe 'tools/sort-files --candidates' do
  let(:sort_files) { "#{LKP_SRC}/tools/sort-files" }

  def sort_files_output(*args)
    out, err, status = Open3.capture3({ 'LKP_SRC' => LKP_SRC }, sort_files, *args, chdir: LKP_SRC)
    raise "sort-files #{args.first} failed: #{err}" unless status.success?

    out.lines.map(&:chomp)
  end

  it 'accepts every file the sweep sorts' do
    swept = sort_files_output('--list')

    expect(swept).not_to be_empty
    expect(sort_files_output('--candidates', *swept)).to match_array(swept)
  end

  it 'rejects the files of a change no sort rule reads' do
    files = %w[doc/developer/reviewed-code.txt llm/app/agent/worker.py tests/llm/test_worker.py README.md etc/job.yml
               etc/notes.txt programs/stress-ng/README.md distro/adaptation/README.md .github/workflows/code.yml]

    expect(sort_files_output('--candidates', *files)).to be_empty
  end

  it 'accepts the files of each sort rule' do
    files = %w[distro/keep-deb distro/adaptation/debian/10 distro/adaptation-pkg/debian/10 etc/some-list
               programs/stress-ng/depends programs/stress-ng/depends-debian programs/stress-ng/include lib/a.rb
               bin/lkp tools/some-script]

    # a tree whose .gitignore is not a flat sorted list excludes it, so it is no candidate there
    excluded = File.readlines("#{LKP_SRC}/etc/sort-files-exclude", chomp: true).include?('.gitignore')
    files.unshift('.gitignore') unless excluded

    expect(sort_files_output('--candidates', *files)).to match_array(files)
  end
end
