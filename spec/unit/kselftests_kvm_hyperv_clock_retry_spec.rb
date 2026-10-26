require 'spec_helper'
require 'tmpdir'
require "#{LKP_SRC}/lib/bash"

# hyperv_clock (tools/testing/selftests/kvm) reads the Hyper-V reference time
# MSR through two KVM_GET_MSRS ioctls ~30ms apart and asserts that the elapsed
# time agrees with the TSC within 1%, about 300us. Any stall of more than half
# of that inside either ioctl, before the clock is sampled, breaks the
# agreement. On the instrumented kselftests kernel (KASAN, lockdep, kmemleak)
# such stalls are common: the memdup_user() allocation of the ioctl can take
# tens of milliseconds and an RCU softirq can take a few. About 8-15% of the
# runs fail, with no relation to the kernel under test.
#
# A stall is transient while a real clock error is systematic, so
# wrap_kvm_hyperv_clock() makes the test binary retry; a genuine regression
# still fails every attempt.
#
# This extracts and executes the REAL function body against a stand-in binary.
describe 'kselftests kvm group hyperv_clock retry' do
  let(:script_path) { "#{LKP_SRC}/lib/tests/kselftests.sh" }

  def extract_function(name)
    src = File.read(script_path)
    match = src[/^#{name}\(\)\n\{.*?\n\}\n/m]
    raise "could not find function #{name} in #{script_path}" unless match

    match
  end

  # fake_body is the shell body of the stand-in test binary; $count is the
  # number of times it has been run so far.
  def run_wrapped(dir, fake_body)
    FileUtils.mkdir_p("#{dir}/kvm/x86")
    File.write("#{dir}/kvm/x86/hyperv_clock", <<~BASH)
      #!/bin/bash
      count=$(cat #{dir}/count 2>/dev/null || echo 0)
      count=$((count + 1))
      echo $count > #{dir}/count
      #{fake_body}
    BASH
    FileUtils.chmod(0o755, "#{dir}/kvm/x86/hyperv_clock")

    Bash.run(<<~BASH, returns: [0, 254])
      #{extract_function('wrap_kvm_hyperv_clock')}
      cd #{dir}
      group=kvm
      wrap_kvm_hyperv_clock
      ./kvm/x86/hyperv_clock 2>&1
      echo "exit=$?"
    BASH
  end

  it 'passes at once without retrying when the first attempt passes' do
    Dir.mktmpdir do |dir|
      output = run_wrapped(dir, 'exit 0')

      expect(output).to include('exit=0')
      expect(File.read("#{dir}/count").to_i).to eq(1)
    end
  end

  it 'retries a transient failure and passes without the earlier assertion text' do
    Dir.mktmpdir do |dir|
      output = run_wrapped(dir, <<~BASH)
        if [[ $count -lt 3 ]]; then echo "Elapsed time does not match (MSR=1, TSC=2)"; exit 254; fi
        exit 0
      BASH

      expect(output).to include('exit=0')
      expect(output).not_to include('Elapsed time does not match')
      expect(output).to include('passed on attempt 3')
      expect(File.read("#{dir}/count").to_i).to eq(3)
    end
  end

  it 'fails with the last output when every attempt fails' do
    Dir.mktmpdir do |dir|
      output = run_wrapped(dir, 'echo "Elapsed time does not match (MSR=1, TSC=2)"; exit 254')

      expect(output).to include('exit=254')
      expect(output).to include('Elapsed time does not match')
      expect(File.read("#{dir}/count").to_i).to eq(5)
    end
  end

  it 'does nothing on a build without the hyperv_clock binary' do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p("#{dir}/kvm")
      output = Bash.run(<<~BASH)
        #{extract_function('wrap_kvm_hyperv_clock')}
        cd #{dir}
        group=kvm
        wrap_kvm_hyperv_clock
        echo "exit=$?"
      BASH

      expect(output).to include('exit=0')
    end
  end
end
