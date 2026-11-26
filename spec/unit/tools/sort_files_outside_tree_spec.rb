require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

# Regression guard: an explicit file that lies outside $LKP_SRC used to exit 0
# silently (it was "not a target" of that tree), so `sort-files --check <file>`
# gave a false OK whenever LKP_SRC pointed at another tree than the file's.
describe 'tools/sort-files explicit file outside LKP_SRC' do
  let(:sort_files) { "#{LKP_SRC}/tools/sort-files" }

  def run_check(file, fixture_root)
    seed_lib(fixture_root)
    FileUtils.mkdir_p(File.join(fixture_root, 'etc'))
    FileUtils.cp(File.join(LKP_SRC, 'etc', 'sort-files-exclude'), File.join(fixture_root, 'etc', 'sort-files-exclude'))
    Open3.capture3({ 'LKP_SRC' => fixture_root }, sort_files, '--check', file)
  end

  it 'fails with a clear message instead of a false OK' do
    Dir.mktmpdir do |root|
      Dir.mktmpdir do |other|
        file = File.join(other, 'distro', 'adaptation', 'opensuse', 'default')
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, "zebra\nalpha\n")

        stdout, stderr, status = run_check(file, root)

        expect(status.exitstatus).to eq(2)
        expect(stdout + stderr).to include('is outside LKP_SRC')
      end
    end
  end

  it 'still passes a file inside LKP_SRC that no rule covers' do
    Dir.mktmpdir do |root|
      file = File.join(root, 'README.txt')
      File.write(file, "zebra\nalpha\n")

      _, _, status = run_check(file, root)

      expect(status.exitstatus).to eq(0)
    end
  end
end
