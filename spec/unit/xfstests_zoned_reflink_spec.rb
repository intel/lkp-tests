require 'spec_helper'

describe 'lib/tests/xfstests.sh generic/781 on xfs with reflink' do
  let(:script) { File.read("#{LKP_SRC}/lib/tests/xfstests.sh") }

  # generic/781 formats a zloop device with the scratch MKFS_OPTIONS;
  # mkfs.xfs rejects "-mreflink=1" on a zoned device ("reflink not
  # supported on realtime devices with zoned mode specified"), so the test
  # always [not run] in the generic-group-NN batches that set reflink=1.
  it 'excludes generic/781 from xfs runs that set reflink=1' do
    expect(script).to match(%r{\[\[ "\$fs" == "xfs" && "\$MKFS_OPTIONS" == \*reflink=1\* \]\] && echo "generic/781" >>tests/exclude/xfs})
  end
end
