require 'spec_helper'
require "#{LKP_SRC}/lib/bash"

# Several tc-testing tests check exact packet and byte counters after sending
# a single packet, and flake whenever the IPv6 stack emits an MLD report on the
# device at the same time. fixup_tc_testing_no_ipv6 creates new devices with
# IPv6 disabled, including those in the namespaces the nsPlugin creates.
#
# This extracts and executes the REAL function bodies (not hand-copied
# duplicates) with sysctl replaced by a function that only records its
# arguments.
describe 'kselftests tc-testing without ipv6' do
  let(:script_path) { "#{LKP_SRC}/lib/tests/kselftests.sh" }

  def extract_function(name)
    src = File.read(script_path)
    match = src[/^#{name}\(\)\n\{.*?\n\}\n/m]
    raise "could not find function #{name} in #{script_path}" unless match

    match
  end

  def run_fixup(sysctl_status)
    Bash.run("sysctl() { echo \"sysctl $*\"; return #{sysctl_status}; }\n" \
             "die() { echo \"die: $*\"; }\n" \
             "#{extract_function('fixup_tc_testing_no_ipv6')}\nfixup_tc_testing_no_ipv6")
  end

  it 'disables ipv6 on new devices and lets new namespaces inherit that' do
    expect(run_fixup(0)).to eq('sysctl -q -w net.core.devconf_inherit_init_net=1 net.ipv6.conf.default.disable_ipv6=1')
  end

  it 'dies when the sysctl cannot be written' do
    expect(run_fixup(1)).to include('die: disable ipv6 for new devices failed')
  end

  it 'is wired into fixup_tc_testing' do
    expect(extract_function('fixup_tc_testing')).to match(/^\tfixup_tc_testing_no_ipv6$/)
  end
end
