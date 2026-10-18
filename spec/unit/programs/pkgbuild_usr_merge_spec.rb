require 'spec_helper'

# Regression guard for PKGBUILDs that pack files at the archive root under
# bin/, sbin/, lib/, lib32/ or lib64/.
#
# Package archives are overlaid on the rootfs by the kernel's initramfs
# unpacker. When the archive contains a directory entry whose name is a
# symlink in the rootfs (/bin -> usr/bin on a usr-merged distro such as
# Debian 13), the unpacker unlinks the symlink and creates a real directory
# in its place. /bin/sh and every other binary under /bin then vanish, so any
# systemd unit started through /bin/sh fails and the job hangs after boot.
# Pack under usr/ instead; it exists as a real directory on every rootfs.
describe 'PKGBUILDs packing for a usr-merged rootfs' do
  root_dirs = %w[bin sbin lib lib32 lib64].freeze
  root_dir_dst = %r{\$\{?pkgdir\}?/(?:#{root_dirs.join('|')})(?:/|["'\s]|$)}

  pkgbuilds = Dir[File.join(LKP_SRC, 'programs', '*', 'pkg', 'PKGBUILD')]

  it 'finds PKGBUILDs to check' do
    expect(pkgbuilds).not_to be_empty
  end

  pkgbuilds.each do |pkgbuild|
    it "#{pkgbuild.delete_prefix("#{LKP_SRC}/")} does not pack under a root-level symlinked directory" do
      offenders = File.readlines(pkgbuild).each_with_index.filter_map do |line, idx|
        "#{idx + 1}: #{line.strip}" if line.match?(root_dir_dst) && !line.lstrip.start_with?('#')
      end

      expect(offenders).to be_empty
    end
  end
end
