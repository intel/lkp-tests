require 'spec_helper'
require 'open3'

describe 'etc/ignore-stderr/kunit' do
  patterns = File.join(LKP_SRC, 'etc/ignore-stderr/kunit')

  # same filter as LKP::Stderr#contents: whole-line extended regexp match
  def kept_lines(patterns, lines)
    out, = Open3.capture2('grep', '-v', '-x', '-E', '-f', patterns, stdin_data: "#{lines.join("\n")}\n")
    out.split("\n")
  end

  it 'ignores the init error of self-test modules that unload themselves on purpose' do
    lines = [
      "modprobe: ERROR: could not insert 'test_rslib': Resource temporarily unavailable",
      "modprobe: ERROR: could not insert 'find_bit_benchmark': Invalid argument"
    ]
    expect(kept_lines(patterns, lines)).to be_empty
  end

  it 'keeps the same error of a module that is not meant to unload itself' do
    line = "modprobe: ERROR: could not insert 'test_bitmap': Invalid argument"
    expect(kept_lines(patterns, [line])).to eq [line]
  end
end
