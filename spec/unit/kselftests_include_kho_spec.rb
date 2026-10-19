require 'spec_helper'

# The kselftests kernel is built once from the union of every group's
# need_kconfig. With CONFIG_KEXEC_HANDOVER_ENABLE_DEFAULT=y that kernel
# reserves most of RAM as KHO scratch on every boot, so the large initramfs
# of every group OOMs while unpacking and the machine reboots silently.
describe 'programs/kselftests/include' do
  it 'does not enable KEXEC_HANDOVER by default for all groups' do
    content = File.read("#{LKP_SRC}/programs/kselftests/include")

    expect(content).not_to match(/^\s*-\s*KEXEC_HANDOVER_ENABLE_DEFAULT:\s*y\b/)
  end
end
