require 'spec_helper'

# Two builds of the lkp-src package (for example two concurrent builds of a custom lkp initrd by the same user)
# must not share a work directory, or one removes the tree the other is still copying.
describe 'programs/lkp-src/pkg/PKGBUILD' do
  pkgbuild = File.read(File.expand_path('../../programs/lkp-src/pkg/PKGBUILD', __dir__))

  it 'does not stage the package in a fixed per-user directory' do
    expect(pkgbuild).not_to match(%r{tmp_dir=/tmp/lkp_initrd-\$USER\s*$})
  end

  it 'creates a unique work directory and removes it afterwards' do
    expect(pkgbuild).to include('tmp_dir=$(mktemp -d ')
    expect(pkgbuild).to include(%(rm -rf "$tmp_dir"))
  end
end
