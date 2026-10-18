require 'spec_helper'
require "#{LKP_SRC}/lib/lkp_path"

describe 'etc/stat-denylist' do
  it 'does not deny allowed stat' do
    denylist = File.readlines(LKP::Path.etc('stat-denylist')).map(&:chomp)
    allowlist = File.readlines(LKP::Path.etc('stat-allowlist'))
                    .map(&:chomp)
                    .map { |stat| stat.tr('\\', '').sub(/^\^/, '') }

    actual = denylist.select do |denied_stat|
      denied_stat = Regexp.new(denied_stat)
      allowlist.any? { |stat| stat =~ denied_stat }
    end

    expect(actual).to be_empty
  end

  # An ISA-only watchdog driver (CONFIG_WDT) requests IRQ 11 without
  # IRQF_SHARED and collides with a PCI NIC wired to the same line. It is a
  # config artifact of randconfig kernels, not a regression of any commit.
  it 'denies the wdt501p irq flags mismatch stat' do
    stat = 'dmesg.genirq:Flags_mismatch_irq##(eth#)vs.#(wdt501p)'
    denylist = File.readlines(LKP::Path.etc('stat-denylist')).map(&:chomp)

    expect(denylist.any? { |pattern| stat =~ Regexp.new(pattern) }).to be true
  end
end
