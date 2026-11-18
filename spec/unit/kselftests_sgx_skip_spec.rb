require 'spec_helper'
require 'tmpdir'
require "#{LKP_SRC}/lib/bash"

# On a host without SGX (client CPUs such as Raptor Lake) /dev/sgx_enclave is
# absent and every sgx case fails with "Unable to open /dev/sgx_enclave".
# fixup_sgx() in lib/tests/kselftests.sh must report the group as skipped
# (status 3, which run_tests() treats as "skip this group") and leave a host
# that has the device alone.
#
# This extracts and executes the REAL fixup_sgx function, pointing its device
# path at a scratch file.
describe 'kselftests sgx group without /dev/sgx_enclave' do
  let(:script_path) { "#{LKP_SRC}/lib/tests/kselftests.sh" }

  def extract_function(name)
    src = File.read(script_path)
    match = src[/^#{name}\(\)\n\{.*?\n\}\n/m]
    raise "could not find function #{name} in #{script_path}" unless match

    match
  end

  def run_fixup_sgx(device)
    body = extract_function('fixup_sgx').gsub('/dev/sgx_enclave', device)
    Bash.run(<<~BASH)
      #{body}
      fixup_sgx
      echo "status=$?"
    BASH
  end

  it 'reports a TAP skip and returns 3 when the device is missing' do
    Dir.mktmpdir do |dir|
      output = run_fixup_sgx("#{dir}/sgx_enclave")

      expect(output).to include('# selftests: sgx: test_sgx')
      expect(output).to match(/^ok 1 selftests: sgx: test_sgx # SKIP /)
      expect(output).to include('status=3')
    end
  end

  it 'runs the group untouched when the device exists' do
    Dir.mktmpdir do |dir|
      File.write("#{dir}/sgx_enclave", '')
      output = run_fixup_sgx("#{dir}/sgx_enclave")

      expect(output.strip).to eq('status=0')
    end
  end

  it 'makes run_tests() continue with the next group on status 3' do
    src = File.read(script_path)
    expect(src).to match(/\[\[ \$exit_status = 3 \]\] && \{\n\s+clean_test_group \$group\n\s+continue\n\s+\}/)
  end
end
