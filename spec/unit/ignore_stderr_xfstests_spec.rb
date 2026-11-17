require 'spec_helper'
require 'open3'

describe 'etc/ignore-stderr/xfstests' do
  patterns = File.join(LKP_SRC, 'etc/ignore-stderr/xfstests')

  # same filter as LKP::Stderr#contents: whole-line extended regexp match
  def kept_lines(patterns, lines)
    out, = Open3.capture2('grep', '-v', '-x', '-E', '-f', patterns, stdin_data: "#{lines.join("\n")}\n")
    out.split("\n")
  end

  it 'ignores the benign mkudffs partition warnings' do
    lines = [
      'mkudffs: Warning: Creating new UDF filesystem on partition, and not on whole disk device',
      'mkudffs: Warning: UDF filesystem on partition cannot be read on Apple systems'
    ]
    expect(kept_lines(patterns, lines)).to be_empty
  end

  it 'keeps a real mkudffs error' do
    line = 'mkudffs: Error: Invalid value for option --media-type'
    expect(kept_lines(patterns, [line])).to eq [line]
  end
end
