require 'spec_helper'
require 'open3'

# Runs the real sbin/split-job as a subprocess, as its option handling lives in
# the script itself.
describe 'sbin/split-job' do
  def split_job(*args)
    out, err, status = Open3.capture3({ 'LKP_SRC' => LKP_SRC }, RbConfig.ruby, File.join(LKP_SRC, 'sbin/split-job'), *args)
    [out, err, status.exitstatus]
  end

  it 'prints the usage for an empty command line' do
    out, err, status = split_job

    expect([out, err, status]).to match [/\AUsage: split-job \[options\] jobs\.\.\./, '', 0]
  end

  it 'reports a test box without hosts file' do
    out, _err, status = split_job('-t', 'no-such-testbox', 'job.yaml')

    expect([out, status]).to eq ["hosts/no-such-testbox doesn't exist, please rerun \"lkp install\"\n", 0]
  end
end
