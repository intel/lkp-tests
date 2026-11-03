require 'spec_helper'
require 'tmpdir'
require "#{LKP_SRC}/lib/bash"

# test_stress_03.sh (tools/testing/selftests/ublk) runs fio on several ublk
# devices and removes them under IO. It takes 65-130s, close to the ublk
# group's upstream "timeout=150" (tools/testing/selftests/ublk/settings), so a
# slightly slower run is reported as TIMEOUT. fixup_ublk() in
# lib/tests/kselftests.sh must raise the group timeout.
#
# This extracts and executes the REAL fixup_ublk function body, stubbing only
# the mount environment, and asserts on the settings file it leaves behind.
describe 'kselftests ublk group timeout' do
  let(:script_path) { "#{LKP_SRC}/lib/tests/kselftests.sh" }

  def extract_function(name)
    src = File.read(script_path)
    match = src[/^#{name}\(\)\n\{.*?\n\}\n/m]
    raise "could not find function #{name} in #{script_path}" unless match

    match
  end

  def run_fixup_ublk(dir)
    script = <<~BASH
      set -e
      mkdir() { :; }
      mountpoint() { return 0; }
      #{extract_function('fixup_ublk')}
      cd #{dir}
      group=ublk
      command mkdir -p $group
      echo timeout=150 >$group/settings
      fixup_ublk
      cat $group/settings
    BASH
    Bash.run(script)
  end

  it 'replaces the upstream 150s timeout with a larger one' do
    Dir.mktmpdir do |dir|
      output = run_fixup_ublk(dir)

      timeout = output[/^timeout=(\d+)$/, 1]
      expect(timeout).not_to be_nil
      expect(timeout.to_i).to be > 150
    end
  end
end
