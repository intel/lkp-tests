require 'spec_helper'
require 'open3'
require 'tmpdir'

describe 'lib/tests/ltp.sh build_fw_load_module' do
  # run the function with build_module stubbed to print its argument
  def built_dirs(subdirs)
    Dir.mktmpdir do |bench|
      subdirs.each { |d| FileUtils.mkdir_p(File.join(bench, 'testcases/kernel/firmware', d)) }
      script = <<~SH
        . #{LKP_SRC}/lib/tests/ltp.sh
        get_benchmark_path() { echo #{bench}; }
        build_module() { echo "$1"; }
        build_fw_load_module
      SH
      out, = Open3.capture2('bash', '-c', script, err: File::NULL)
      out.split("\n")
    end
  end

  it 'builds the renamed fw_load directory' do
    expect(built_dirs(%w[fw_load])).to eq ['testcases/kernel/firmware/fw_load']
  end

  it 'builds the old fw_load_kernel directory' do
    expect(built_dirs(%w[fw_load_kernel])).to eq ['testcases/kernel/firmware/fw_load_kernel']
  end

  it 'builds nothing when neither exists' do
    expect(built_dirs([])).to be_empty
  end
end
