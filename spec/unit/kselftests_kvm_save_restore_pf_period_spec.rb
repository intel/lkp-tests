require 'spec_helper'
require 'fileutils'
require 'tmpdir'
require "#{LKP_SRC}/lib/bash"

# save_restore_pf_stress_test (tools/testing/selftests/kvm) restores a fresh VM
# in each of 500 iterations while a helper thread sends SIGUSR1 to the vCPU
# thread every 1ms, and asserts that the guest handled at least one #PF. On a
# kernel built with KASAN and lockdep, faulting the restored guest's working
# set back in takes longer than 1ms, so every KVM_RUN is interrupted before the
# first #PF and the test fails with "No guest page faults triggered".
# fixup_kvm() spaces the signals 10ms apart before the group is built.
#
# This extracts and executes the REAL fixup_kvm function body against a scratch
# copy of the test source, stubbing only the modprobe/lsmod environment probe
# and pointing /dev/cpu_dma_latency at a path that does not exist.
describe 'kselftests kvm group save_restore_pf_stress_test signal period' do
  let(:script_path) { "#{LKP_SRC}/lib/tests/kselftests.sh" }

  def extract_function(name)
    src = File.read(script_path)
    match = src[/^#{name}\(\)\n\{.*?\n\}\n/m]
    raise "could not find function #{name} in #{script_path}" unless match

    match
  end

  def run_kvm_fixup(dir)
    script = <<~BASH
      set -e
      lsmod() { echo kvm_intel; }
      modprobe() { :; }
      #{extract_function('fixup_kvm').gsub('/dev/cpu_dma_latency', "#{dir}/missing")}
      cd #{dir}
      group=kvm
      fixup_kvm
    BASH
    Bash.run(script)
  end

  def write_test_source(dir, body)
    FileUtils.mkdir_p("#{dir}/kvm/x86")
    File.write("#{dir}/kvm/x86/save_restore_pf_stress_test.c", body)
  end

  it 'spaces the SIGUSR1 signals 10ms apart' do
    Dir.mktmpdir do |dir|
      write_test_source(dir, "\t\tpthread_kill(vcpu_thread, SIGUSR1);\n\t\tusleep(msecs_to_usecs(1));\n")

      run_kvm_fixup(dir)

      source = File.read("#{dir}/kvm/x86/save_restore_pf_stress_test.c")
      expect(source).to include('usleep(msecs_to_usecs(10));')
      expect(source).not_to include('usleep(msecs_to_usecs(1));')
    end
  end

  it 'does not fail on a kernel without the test source' do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p("#{dir}/kvm")

      expect { run_kvm_fixup(dir) }.not_to raise_error
    end
  end
end
