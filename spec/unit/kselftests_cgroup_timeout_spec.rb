require 'spec_helper'
require 'tmpdir'
require "#{LKP_SRC}/lib/bash"

# run_tests() in lib/tests/kselftests.sh raises the runner's default per-test
# timeout to 300 seconds, but a group's "settings" file takes precedence over
# that default. Some kernel trees ship tools/testing/selftests/cgroup/settings
# with "timeout=120", which is too short for test_memcontrol and
# test_cpuset_prs.sh on a busy host, so fixup_cgroup() must raise it.
#
# This extracts and executes the REAL fixup_cgroup function body and asserts
# on the settings file it leaves behind.
describe 'kselftests cgroup group timeout' do
  let(:script_path) { "#{LKP_SRC}/lib/tests/kselftests.sh" }

  def extract_function(name)
    src = File.read(script_path)
    match = src[/^#{name}\(\)\n\{.*?\n\}\n/m]
    raise "could not find function #{name} in #{script_path}" unless match

    match
  end

  def skip_standalone_cgroup_tests
    extract_function('skip_standalone_cgroup_tests')
  end

  def run_fixup_cgroup(dir, settings)
    setup = settings ? "echo '#{settings}' >$group/settings" : ':'
    script = <<~BASH
      set -e
      #{extract_function('fixup_cgroup')}
      #{skip_standalone_cgroup_tests}
      cd #{dir}
      group=cgroup
      mkdir -p $group
      touch $group/Makefile
      #{setup}
      fixup_cgroup
      cat $group/settings 2>/dev/null || true
    BASH
    Bash.run(script)
  end

  it 'replaces the 120s upstream timeout with the 300s runner default' do
    Dir.mktmpdir do |dir|
      output = run_fixup_cgroup(dir, 'timeout=120')

      expect(output[/^timeout=(\d+)$/, 1].to_i).to eq(300)
    end
  end

  it 'keeps an upstream timeout that is already longer' do
    Dir.mktmpdir do |dir|
      output = run_fixup_cgroup(dir, 'timeout=600')

      expect(output[/^timeout=(\d+)$/, 1].to_i).to eq(600)
    end
  end

  it 'does not create a settings file when the tree has none' do
    Dir.mktmpdir do |dir|
      output = run_fixup_cgroup(dir, nil)

      expect(output).to eq('')
    end
  end
end
