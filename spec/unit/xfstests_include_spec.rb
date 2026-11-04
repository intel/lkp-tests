require 'spec_helper'

# xfs-no-xfs-bug-on-assert runs tests that corrupt the filesystem to reach
# ASSERT() paths. Without CONFIG_XFS_WARN (or XFS_DEBUG) ASSERT() is compiled
# out, so whether those paths are checked would depend on whatever else the
# shared functional kernel was built with.
describe 'programs/xfstests/include' do
  it 'builds the kernel with XFS_WARN for xfs' do
    content = File.read("#{LKP_SRC}/programs/xfstests/include")
    xfs_block = content[/^% elsif job\['fs'\] == "xfs"\n(.*?)^% end/m, 1]

    expect(xfs_block).to match(/^- XFS_WARN: y$/)
  end
end
