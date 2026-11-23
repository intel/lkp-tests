require 'spec_helper'

describe 'lib/tests/xfstests.sh setup_zoned_nullb' do
  let(:modprobe_line) do
    File.readlines("#{LKP_SRC}/lib/tests/xfstests.sh").grep(/modprobe null_blk/).first
  end

  # null_blk has no "size" parameter (the kernel ignores it with
  # "unknown parameter 'size' ignored") and falls back to its 250 GiB
  # default; the capacity must be given as gb=<GiB>.
  it 'sizes the zoned device with the gb parameter' do
    expect(modprobe_line).to match(/\bgb=\d+\b/)
  end

  # Without memory_backed=1 null_blk reads back zeros, so every metadata
  # block mkfs.xfs wrote fails its CRC check.
  it 'keeps the written data' do
    expect(modprobe_line).to match(/\bmemory_backed=1\b/)
  end

  it 'does not pass the nonexistent size parameter' do
    expect(modprobe_line).not_to match(/\bsize=/)
  end

  # An external realtime device (xfs-realtime groups) is a plain partition;
  # a zoned xfs data device needs a zoned rtdev, so mkfs.xfs fails with
  # "Resetting zones... FAILED (-25)" and no test runs.
  it 'does not put the zoned device in front of an external realtime device' do
    guard = File.readlines("#{LKP_SRC}/lib/tests/xfstests.sh").grep(/test_needs_zoned_nullb "\$test"/).first
    expect(guard).to include('SCRATCH_RTDEV')
  end
end
